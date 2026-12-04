FROM debian:bookworm-slim AS builder

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    cmake \
    git \
    libssl-dev \
    libpcre2-dev \
    pkg-config \
    ca-certificates && \
    rm -rf /var/lib/apt/lists/*

RUN git clone --depth 1 https://github.com/accel-ppp/accel-ppp.git /src/accel-ppp && \
    mkdir -p /src/accel-ppp/build && cd /src/accel-ppp/build && \
    cmake \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=/usr \
      -DCMAKE_INSTALL_LIBDIR=lib \
      -DBUILD_IPOE_DRIVER=FALSE \
      -DBUILD_VLAN_MON_DRIVER=FALSE \
      -DRADIUS=FALSE \
      -DLUA=FALSE \
      -DNETSNMP=FALSE \
      -DLOG_PGSQL=FALSE \
      -DSHAPER=FALSE \
      .. && \
    make -j"$(nproc)" && \
    make DESTDIR=/out install && \
    test -x /out/usr/sbin/accel-pppd && \
    find /out -name 'libsstp.so' | grep -q . && \
    find /out -name 'libl2tp.so' | grep -q . && \
    find /out -name 'libchap-secrets.so' | grep -q .

FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    openssl \
    libssl3 \
    libpcre2-8-0 \
    iptables \
    iproute2 \
    ca-certificates \
    procps && \
    rm -rf /var/lib/apt/lists/*

COPY --from=builder /out/usr/ /usr/
RUN printf '%s\n' '/usr/lib/accel-ppp' '/usr/lib64/accel-ppp' '/usr/lib/x86_64-linux-gnu/accel-ppp' > /etc/ld.so.conf.d/accel-ppp.conf && \
    ldconfig && \
    mkdir -p /etc/accel-ppp/ssl /var/log/accel-ppp /run/accel-ppp

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN sed -i 's/\r$//' /usr/local/bin/entrypoint.sh && \
    chmod +x /usr/local/bin/entrypoint.sh

EXPOSE 8443/tcp 1701/udp

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
