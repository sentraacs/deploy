FROM alpine:3.21

RUN apk add --no-cache openvpn easy-rsa bash openssl iptables iproute2 grep

COPY auth-check.sh /usr/local/bin/auth-check.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN sed -i 's/\r$//' /usr/local/bin/auth-check.sh /usr/local/bin/entrypoint.sh && \
    chmod +x /usr/local/bin/auth-check.sh /usr/local/bin/entrypoint.sh

EXPOSE 1194/tcp

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
