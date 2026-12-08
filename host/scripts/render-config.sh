#!/usr/bin/env bash
#
# Renders this instance's Liferay configuration from /etc/liferay-ec2/host.env and SSM Parameter Store:
#
#   /opt/liferay-ec2/runtime/files/portal-ext.properties
#   /opt/liferay-ec2/runtime/files/osgi/configs/...ElasticsearchConfiguration.config
#   /opt/liferay-ec2/runtime/files/jgroups/*.xml                (high availability only)
#   /opt/liferay-ec2/runtime/files/deploy/license.xml           (from S3, if uploaded)
#   /opt/liferay-ec2/docker/.env                                (Docker Compose settings)
#   /opt/liferay-ec2/runtime/tomcat.env                         (Tomcat runtime only)
#   /opt/liferay-ec2/runtime/cloudwatch-agent.json              (CLOUDWATCH_LOGS=true only)
#
# The Docker runtime mounts runtime/files at /mnt/liferay/files; the Tomcat runtime copies it
# into /opt/liferay. Safe to run again: it rewrites every file. Restart Liferay to apply changes.

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

umask 077

mkdir -p "${FILES_DIR}/osgi/configs" "${FILES_DIR}/deploy"

# The Tomcat runtime's liferay user reads runtime/files; everything else in runtime/ stays root-only.
chmod 755 "${RUNTIME_DIR}"

DB_PASSWORD=$(get_secret db/password)
ADMIN_PASSWORD=$(get_secret liferay/admin-password)
PRIVATE_IP=$(imds local-ipv4)
JDBC_URL="jdbc:postgresql://${DB_HOST}:5432/${DB_NAME}"

# Liferay's default valid hosts, plus this instance's IP, the load balancer and the virtual host.
valid_hosts() {
	local hosts="localhost,127.0.0.1,[::1],[0:0:0:0:0:0:0:1],${PRIVATE_IP}"

	[ -n "${ALB_DNS_NAME:-}" ] && hosts="${hosts},${ALB_DNS_NAME}"
	[ -n "${VIRTUAL_HOST:-}" ] && hosts="${hosts},${VIRTUAL_HOST}"

	echo "${hosts}"
}

log "Rendering configuration for ${STACK} (${MODE}, ${ROLE}, ${RUNTIME}) on ${PRIVATE_IP}"

if is_liferay_node; then
	{
		echo "# Rendered by ${LIFERAY_EC2_DIR}/scripts/render-config.sh. Do not edit: change"
		echo "# /etc/liferay-ec2/host.env or the template, then run render-config.sh again."
		echo
		echo "jdbc.default.driverClassName=org.postgresql.Driver"
		echo "jdbc.default.url=${JDBC_URL}"
		echo "jdbc.default.username=${DB_USER}"
		echo "jdbc.default.password=${DB_PASSWORD}"
		echo
		echo "setup.wizard.enabled=false"
		echo "default.admin.password=${ADMIN_PASSWORD}"
		echo
		echo "# Behind the Application Load Balancer"
		echo "web.server.forwarded.host.enabled=true"
		echo "web.server.forwarded.protocol.enabled=true"
		echo
		echo "# Host names Liferay answers to. Anything else gets HTTP 500 (\"Invalid host name\")."
		echo "# The ALB health check uses this instance's private IP; browsers use the ALB DNS"
		echo "# name, or the virtual host once you have one."
		echo "virtual.hosts.valid.hosts=$(valid_hosts)"

		if [ "${HTTPS}" = "true" ]; then
			echo "web.server.protocol=https"
		fi

		if [ -n "${VIRTUAL_HOST}" ]; then
			echo "company.default.virtual.host.name=${VIRTUAL_HOST}"
		fi

		if [ "${MODE}" = "ha" ]; then
			echo
			echo "# Cluster Link over TCP unicast. AWS VPCs have no multicast, so nodes find"
			echo "# each other through a JGroups table in the shared PostgreSQL database."
			echo "cluster.link.enabled=true"
			echo "cluster.link.autodetect.address=${DB_HOST}:5432"
			echo "cluster.link.channel.properties.control=${LIFERAY_HOME}/jgroups/control.xml"
			echo "cluster.link.channel.properties.transport.0=${LIFERAY_HOME}/jgroups/transport.xml"
		fi

		if [ "${MCP_ENABLED:-false}" = "true" ]; then
			echo
			echo "# Liferay MCP server at /o/mcp (beta feature in 2026.Q3). Also needs"
			echo "# osgi/configs/com.liferay.mcp.server.rest.internal.configuration.MCPServerConfiguration.config."
			echo "feature.flag.LPD-63311=true"
		fi

		echo
		echo "# Settings shared by every node, from the sample workspace's configs/ec2 (if deployed)"
		echo "include-and-override=\${liferay.home}/portal-workspace.properties"
	} > "${FILES_DIR}/portal-ext.properties"

	cat > "${FILES_DIR}/osgi/configs/com.liferay.portal.search.elasticsearch8.configuration.ElasticsearchConfiguration.config" <<CONFIG
authenticationEnabled=B"false"
httpSSLEnabled=B"false"
networkHostAddresses=["${ES_URL}"]
operationMode="REMOTE"
productionModeEnabled=B"true"
CONFIG

	# 2026.Q3: the MCP server answers only when this instance-scoped configuration is enabled too;
	# without it /o/mcp returns 404 and nothing is logged.
	MCP_CONFIG="${FILES_DIR}/osgi/configs/com.liferay.mcp.server.rest.internal.configuration.MCPServerConfiguration.config"

	if [ "${MCP_ENABLED:-false}" = "true" ]; then
		echo 'enabled=B"true"' > "${MCP_CONFIG}"
	else
		rm -f "${MCP_CONFIG}"
	fi

	if [ "${MODE}" = "ha" ]; then
		mkdir -p "${FILES_DIR}/jgroups"

		for CHANNEL in control:7800 transport:7801; do
			NAME="${CHANNEL%%:*}"
			PORT="${CHANNEL##*:}"

			sed \
				-e "s|@BIND_ADDR@|${PRIVATE_IP}|g" \
				-e "s|@BIND_PORT@|${PORT}|g" \
				-e "s|@JDBC_URL@|${JDBC_URL}|g" \
				-e "s|@DB_USER@|${DB_USER}|g" \
				-e "s|@DB_PASSWORD@|${DB_PASSWORD}|g" \
				"${LIFERAY_EC2_DIR}/config/jgroups-tcp-jdbc-ping.xml" > "${FILES_DIR}/jgroups/${NAME}.xml"
		done
	fi

	if aws s3 cp "s3://${BUCKET}/license/license.xml" "${FILES_DIR}/deploy/license.xml" --only-show-errors; then
		log "License copied from s3://${BUCKET}/license/license.xml"
	else
		rm -f "${FILES_DIR}/deploy/license.xml"
		log "WARNING: no license at s3://${BUCKET}/license/license.xml. Liferay will not become ready without one."
	fi

	chown -R "${LIFERAY_UID}:${LIFERAY_UID}" "${FILES_DIR}"
fi

PROFILES=()

if is_liferay_node && [ "${RUNTIME}" = "docker" ]; then
	PROFILES+=(liferay)
fi

if [ "${MODE}" = "single" ]; then
	PROFILES+=(db search)
fi

if [ "${ROLE}" = "search" ]; then
	PROFILES+=(search)
fi

ES_NETWORK_HOST=127.0.0.1

if [ "${ROLE}" = "search" ]; then
	ES_NETWORK_HOST=0.0.0.0
fi

cat > "${COMPOSE_DIR}/.env" <<ENV
# Rendered by render-config.sh
COMPOSE_PROFILES=$(IFS=,; echo "${PROFILES[*]}")
LIFERAY_IMAGE=$(current_liferay_image)
LIFERAY_JVM_OPTS=-Xms${LIFERAY_HEAP} -Xmx${LIFERAY_HEAP}
LIFERAY_DOCLIB_DIR=${DOCLIB_DIR}
DB_NAME=${DB_NAME}
DB_USER=${DB_USER}
DB_PASSWORD=${DB_PASSWORD}
ES_VERSION=${ES_VERSION}
ES_HEAP=${ES_HEAP}
ES_NETWORK_HOST=${ES_NETWORK_HOST}
ENV

# CloudWatch Logs: containers log through Docker's awslogs driver (compose.cloudwatch.yaml), and
# the CloudWatch agent ships the bootstrap log, the Tomcat runtime's Liferay logs, and memory and
# disk metrics. COMPOSE_FILE needs absolute paths: Compose resolves it from the current directory.
AGENT_CONFIG="${RUNTIME_DIR}/cloudwatch-agent.json"

if [ "${CLOUDWATCH_LOGS:-false}" = "true" ]; then
	LOG_STREAM="${INSTANCE_NAME:-${STACK}-${ROLE}-${PRIVATE_IP}}"

	cat >> "${COMPOSE_DIR}/.env" <<ENV
COMPOSE_FILE=${COMPOSE_DIR}/compose.yaml:${COMPOSE_DIR}/compose.cloudwatch.yaml
AWS_REGION=${REGION}
LOG_GROUP_PREFIX=${LOG_GROUP_PREFIX}
LOG_STREAM=${LOG_STREAM}
ENV

	COLLECT_LIST=$(jq -n --arg prefix "${LOG_GROUP_PREFIX}" --arg stream "${LOG_STREAM}" '[
		{file_path: "/var/log/liferay-ec2-bootstrap.log", log_group_name: "\($prefix)/bootstrap", log_stream_name: $stream}
	]')

	# The Tomcat runtime logs to the journal and to Liferay's own daily files; ship the files.
	if is_liferay_node && [ "${RUNTIME}" = "tomcat" ]; then
		COLLECT_LIST=$(jq --arg prefix "${LOG_GROUP_PREFIX}" --arg stream "${LOG_STREAM}" '. + [
			{file_path: "'"${LIFERAY_HOME}"'/logs/liferay.*.log", log_group_name: "\($prefix)/liferay", log_stream_name: $stream,
			 multi_line_start_pattern: "^\\d{4}-\\d{2}-\\d{2} "}
		]' <<< "${COLLECT_LIST}")
	fi

	# Memory and root disk use per instance (namespace CWAgent, dimension InstanceId), for the
	# alarms in terraform/monitoring.tf. ${aws:InstanceId} is filled in by the agent.
	jq -n --argjson collect "${COLLECT_LIST}" '{
		agent: {run_as_user: "root"},
		logs: {logs_collected: {files: {collect_list: $collect}}},
		metrics: {
			namespace: "CWAgent",
			append_dimensions: {InstanceId: "${aws:InstanceId}"},
			aggregation_dimensions: [["InstanceId"]],
			metrics_collected: {
				mem: {measurement: ["mem_used_percent"], metrics_collection_interval: 60},
				disk: {measurement: ["used_percent"], resources: ["/"], metrics_collection_interval: 60}
			}
		}
	}' > "${AGENT_CONFIG}"
else
	rm -f "${AGENT_CONFIG}"
fi

if is_liferay_node && [ "${RUNTIME}" = "tomcat" ]; then
	# Corretto's real folder (for example /usr/lib/jvm/java-21-amazon-corretto.x86_64).
	if command -v java > /dev/null; then
		JAVA_HOME_DIR=$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")
	else
		JAVA_HOME_DIR=/usr/lib/jvm/java-21-amazon-corretto
	fi

	cat > "${RUNTIME_DIR}/tomcat.env" <<ENV
JAVA_HOME=${JAVA_HOME_DIR}
# Appended to CATALINA_OPTS at the end of tomcat/bin/setenv.sh, so it overrides the bundle's -Xmx.
LIFERAY_EC2_JVM_OPTS=-Xms${LIFERAY_HEAP} -Xmx${LIFERAY_HEAP}
ENV
fi

log "Configuration rendered (profiles: ${PROFILES[*]:-none})"
