#! /bin/bash
#
# HCLOUD_TYPE:  cpx02		# cpx02 1GB, cpx21 4GB, cpx41 8G
# HCLOUD_IMAGE: debian-13
# DNS_NAME: scality-s3-DATE
#
## This setup seems to be somewhat outdated:
# [cloudserver] | (node:62) NOTE: The AWS SDK for JavaScript (v2) is in maintenance mode.
# [cloudserver] |  SDK releases are limited to address critical bug fixes and security issues only.
# [cloudserver] |
# [cloudserver] | Please migrate your code to use AWS SDK for JavaScript (v3).
# [cloudserver] | For more information, check the blog post at https://a.co/cUPnyil
#
#
source env.sh	# DNS_NAME


s3_region=us-east-1
key_id="s3user-key"
key_secret="$(tr -dc 'a-z0-9' < /dev/urandom | head -c 8)"

export LC_ALL=C
export DEBIAN_FRONTEND=noninteractive
apt purge -y apache2
# with aardvark-dns, we get dns name resolution for container name. This is a nice podman advantage feature.
apt install -y s3cmd podman podman-compose aardvark-dns

if [ -n "$HCLOUD_DNS_ZONE" ]; then
  domainname "$HCLOUD_DNS_ZONE"
fi

cat > ~/.s3cfg <<EOF
[default]
access_key = $key_id
secret_key = $key_secret

# Endpoint served by nginx with TLS offloading
host_base = $DNS_NAME
host_bucket = $DNS_NAME
use_https = True

# Path-style: https://host/bucket instead of https://bucket.host/
# (you only have a cert for the bare hostname, no wildcard)
bucket_location = $s3_region
enable_path_style_url = True

# Self-signed certificate: disable both checks
check_ssl_certificate = False
check_ssl_hostname = False

# Signature handling — CloudServer supports both; v4 is the modern default
signature_v2 = False

# Sensible defaults
multipart_chunk_size_mb = 50
socket_timeout = 300
EOF

cd init/scality-s3-cloudserver
cat > .env<<EOF
SCALITY_ACCESS_KEY_ID=$key_id
SCALITY_SECRET_ACCESS_KEY=$key_secret
S3_HOSTNAME=$DNS_NAME
S3_REGION=$s3_region
TLS_CERT=/etc/letsencrypt/live/${DNS_NAME}/fullchain.pem
TLS_KEY=/etc/letsencrypt/live/${DNS_NAME}/privkey.pem
EOF

mkdir -p localData localMetadata
podman compose up -d
sleep 5
podman compose logs -n	# no -f here, so that we can continue
echo ==========

bucket=demo

s3cmd --dump-config | grep -E '(host_|access_key|secret)'
s3cmd ls	# just test if we can connect.
s3cmd mb s3://$bucket
s3cmd put nginx.conf docker-compose.yaml s3://$bucket	# small files
s3cmd put /boot/initrd* /boot/vmlinux* s3://$bucket	# big files
s3cmd du
s3cmd la

