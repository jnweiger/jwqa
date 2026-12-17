#! /bin/bash
#
# HCLOUD_TYPE:  cpx02		# cpx02 1GB, cpx21 4GB, cpx41 8G
# HCLOUD_IMAGE: debian-13
# DNS_NAME: minio-DATE
# DNS_NAME: console-minio-DATE
# ENV_VARS: INIT_ADMIN_PASS
#
source env.sh	# DNS_NAME, INIT_DIR

apt purge -y apache2
# with aardvark-dns, we get dns name resolution for container name. This is a nice podman advantage feature.
apt install -y jq curl openssl s3cmd podman podman-compose aardvark-dns python3-certbot-nginx rclone
systemctl disable nginx
systemctl stop nginx	# in case the certbot-nginx dependency started nginx...


access_key="s3-access-$(openssl rand -hex 2)"
secret_key="$(openssl rand -hex 16)"	# 32 hex bytes.

mkdir -p ~/.config/rclone
cat > ~/.config/rclone/rclone.conf <<EOF
[minio]
type = s3
provider = Other
endpoint = https://$DNS_NAME
access_key_id = $access_key
secret_access_key = $secret_key
EOF

cd $INIT_DIR
cat > .env<<EOF
MINIO_VERSION=RELEASE.2025-10-15T17-29-55Z
# MINIO_VERSION=latest-release
MINIO_HOSTNAME=$DNS_NAME
TLS_CERT=/etc/letsencrypt/live/${DNS_NAME}/fullchain.pem
TLS_KEY=/etc/letsencrypt/live/${DNS_NAME}/privkey.pem
MINIO_ROOT_USER=$access_key
MINIO_ROOT_PASSWORD=$secret_key
EOF

cpu=amd64
test "$(uname -m)" == "aarch64" && cpu=arm64
curl -L -o /usr/local/bin/mc https://github.com/minio/mc/releases/download/RELEASE.2025-08-13T08-35-41Z/mc.linux-$cpu.RELEASE.2025-08-13T08-35-41Z
chmod a+x /usr/local/bin/mc


# htpasswd -b -c ./htpasswd admin "$INIT_ADMIN_PASS"
echo > htpasswd "admin:$(openssl passwd -apr1 "$INIT_ADMIN_PASS")"

mkdir -p data meta
chmod 777 data meta
podman compose up -d
sleep 5
podman compose logs -n 2>&1 # no -f here, so that we can continue
echo ==========

export PODMAN_COMPOSE_WARNING_LOGS=false
echo >> ~/.bashrc 'export PODMAN_COMPOSE_WARNING_LOGS=false'

set -x
bucket=demo

set +x
echo ==========


cat > ~/.s3cfg <<EOF
[default]
access_key = $access_key
secret_key = $secret_key

# Endpoint served by nginx with TLS offloading
host_base = $DNS_NAME
host_bucket = $DNS_NAME
use_https = True

# Path-style: https://host/bucket instead of https://bucket.host/
# (you only have a cert for the bare hostname, no wildcard)
bucket_location = us-east-1
enable_path_style_url = True

# Self-signed certificate: disable both checks
check_ssl_certificate = False
check_ssl_hostname = False

# Signature handling - CloudServer supports both; v4 is the modern default
signature_v2 = False

# Sensible defaults
multipart_chunk_size_mb = 50
socket_timeout = 300
EOF

mc alias set minio https://$DNS_NAME $access_key $secret_key

set -x

s3cmd --dump-config | grep -E '(host_|access_key|secret)'
s3cmd ls	# just test if we can connect.
s3cmd mb s3://$bucket
s3cmd put nginx.conf docker-compose.yaml s3://$bucket	# small files
s3cmd put /boot/initrd* /boot/vmlinuz* s3://$bucket	# big files
s3cmd du s3://$bucket					# seaweedfs makes s3cmd explode, when using du without a bucket.
s3cmd la

rclone lsd minio:
rclone size minio:

mc mb minio/testbucket
mc put /etc/passwd minio/testbucket/
mc ls minio/testbucket/

set +x
cat << EOF
Admin console: https://console-$DNS_NAME
username:      $MINIO_ROOT_USER
password:      $MINIO_ROOT_PASSWORD
EOF
