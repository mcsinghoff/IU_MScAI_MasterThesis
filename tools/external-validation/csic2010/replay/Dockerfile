ARG BASE_IMAGE=owasp/modsecurity:2.9.6-202210230310
FROM ${BASE_IMAGE}

USER root

LABEL org.opencontainers.image.title="CSIC 2010 thesis replay WAF" \
      org.opencontainers.image.description="Pinned ModSecurity 2.9.6 + OWASP CRS 3.2.3 PL1 DetectionOnly replay harness"

COPY crs/ /opt/owasp-crs/
COPY setup.conf /etc/modsecurity.d/setup.conf
COPY httpd-vhosts.conf /usr/local/apache2/conf/extra/httpd-vhosts.conf
COPY healthz /usr/local/apache2/htdocs/healthz
COPY index.html /usr/local/apache2/htdocs/index.html

RUN set -eux; \
    cp /opt/owasp-crs/crs-setup.conf.example /opt/owasp-crs/crs-setup.conf; \
    sed -i -E 's|#(LoadModule headers_module modules/mod_headers.so)|\1|' /usr/local/apache2/conf/httpd.conf; \
    grep -q '^LoadModule headers_module' /usr/local/apache2/conf/httpd.conf; \
    grep -q '^LoadModule unique_id_module' /usr/local/apache2/conf/httpd.conf; \
    test -f /opt/owasp-crs/rules/REQUEST-942-APPLICATION-ATTACK-SQLI.conf