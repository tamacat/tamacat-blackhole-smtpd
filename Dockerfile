# syntax=docker/dockerfile:1
#
# tamacat-blackhole-smtpd — multi-stage build from this directory (no git clone).
#
# The runtime is the official Amazon Corretto image. Java is installed there
# as the apk package amazon-corretto-25 (from apk.corretto.aws), so
# vulnerability scanners such as Amazon Inspector judge it with Corretto's
# advisories; a jlink'ed runtime that belongs to no package is reported as
# "oracle/jre" and matched against Oracle Java's affected versions instead.
#
#   docker build -t tamacat/tamacat-blackhole-smtpd .
#   docker run --rm -d -p 1025:25 tamacat/tamacat-blackhole-smtpd

FROM maven:3.9.16-eclipse-temurin-25 AS build

WORKDIR /build
COPY pom.xml ./
COPY src ./src
# Tests run in CI (mvn verify) before the image build; skip them here.
RUN --mount=type=cache,target=/root/.m2 mvn -B -q package -DskipTests

FROM amazoncorretto:25-alpine3.24

# apk upgrade picks up Alpine security fixes and, through the apk.corretto.aws
# repository the image already has, a new Corretto release before the image
# tag itself is refreshed. CI passes the latest Corretto version and the build
# date, so a cached layer is reused for one day at most and never across a
# Corretto release; otherwise Alpine fixes released after the layer was cached
# would be missed until the next full rebuild.
ARG CORRETTO_VERSION=unknown
ARG BUILD_DATE=unknown
RUN echo "latest Corretto: ${CORRETTO_VERSION}, build date: ${BUILD_DATE}" \
	&& apk upgrade --no-cache \
	&& apk info -v amazon-corretto-25

# Let the non-root user bind port 25. Docker (20.10+) allows that anyway, but
# Podman and Kubernetes do not, so grant CAP_NET_BIND_SERVICE to java itself.
# A binary with file capabilities runs in secure mode, where musl ignores the
# $ORIGIN-relative RPATH java uses to find libjli.so, so list the JDK library
# directories in the musl search path explicitly.
RUN set -eu; \
	jdk="$(readlink -f "${JAVA_HOME}")"; \
	apk add --no-cache --virtual .setcap libcap-utils; \
	setcap cap_net_bind_service=+ep "${jdk}/bin/java"; \
	apk del --no-cache .setcap; \
	echo "/lib:/usr/local/lib:/usr/lib:${jdk}/lib:${jdk}/lib/server" > "/etc/ld-musl-$(uname -m).path"

# Remove packages the server does not use, last because apk removes itself.
# OpenSSL (libssl3 / libcrypto3) is only there for apk and busybox's
# ssl_client; Java has its own TLS and its own cacerts, and no openssl command
# is installed. musl-utils (ldd, getconf, ...) and scanelf are build helpers.
# apk keeps the package database up to date, so scanners still see exactly
# what is installed (including amazon-corretto-25).
RUN apk del --no-cache apk-tools musl-utils \
	&& test ! -e /usr/lib/libssl.so.3 && test ! -e /usr/lib/libcrypto.so.3

COPY --from=build /build/target/tamacat-blackhole-smtpd.jar /opt/tamacat-blackhole-smtpd/tamacat-blackhole-smtpd.jar

ENV BIND_PORT=25

EXPOSE 25

USER 65532:65532

ENTRYPOINT ["java", "-XX:+UseSerialGC", "-XX:TieredStopAtLevel=1", "-jar", "/opt/tamacat-blackhole-smtpd/tamacat-blackhole-smtpd.jar"]
