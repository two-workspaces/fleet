FROM fleetdm/fleet:v5.0.0
USER root
RUN apk add --no-cache bash coreutils curl jq su-exec busybox-extras
# TLS ends at Railway's edge. Everything Fleet writes to disk lives on the /data volume.
ENV FLEET_SERVER_TLS=false \
    FLEET_SERVER_TRUSTED_PROXIES=header:X-Real-IP \
    FLEET_LOGGING_DISABLE_BANNER=true \
    FLEET_MYSQL_MAX_OPEN_CONNS=25 \
    FLEET_MYSQL_MAX_IDLE_CONNS=10 \
    FLEET_VULNERABILITIES_DATABASES_PATH=/data/vulndbs \
    FLEET_SOFTWARE_INSTALLER_STORE_DIR=/data/installers \
    FLEET_SOFTWARE_TITLE_ICON_STORE_DIR=/data/icons \
    FLEET_FILESYSTEM_STATUS_LOG_FILE=/data/logs/osquery_status \
    FLEET_FILESYSTEM_RESULT_LOG_FILE=/data/logs/osquery_result \
    FLEET_FILESYSTEM_AUDIT_LOG_FILE=/data/logs/audit \
    FLEET_FILESYSTEM_ENABLE_LOG_ROTATION=true \
    FLEET_FILESYSTEM_ENABLE_LOG_COMPRESSION=true \
    FLEET_FILESYSTEM_MAX_SIZE=100
COPY --chmod=755 railway-entrypoint.sh /usr/local/bin/railway-entrypoint.sh
ENTRYPOINT ["/usr/local/bin/railway-entrypoint.sh"]
