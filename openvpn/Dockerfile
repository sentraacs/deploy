FROM kylemanna/openvpn:latest

RUN if command -v apk >/dev/null 2>&1; then \
        apk add --no-cache bash openssl iptables iproute2 grep; \
    fi

COPY auth-check.sh /usr/local/bin/auth-check.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN sed -i 's/\r$//' /usr/local/bin/auth-check.sh /usr/local/bin/entrypoint.sh && \
    chmod +x /usr/local/bin/auth-check.sh /usr/local/bin/entrypoint.sh

EXPOSE 1194/tcp

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
