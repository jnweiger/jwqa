#! /bin/bash
#
# HCLOUD_TYPE:  cpx02		# cpx02 1GB, cpx21 4GB, cpx41 8G
# HCLOUD_IMAGE: debian-13
# DNS_NAME: seaweed-DATE
# ENV_VARS: INIT_ADMIN_PASS
#
source env.sh	# DNS_NAME, INIT_DIR

s3_region=us-east-1
access_key="s3-access-$(openssl rand -hex 2)"
secret_key="$(openssl rand -hex 16)"	# 32 hex bytes.

apt purge -y apache2
# with aardvark-dns, we get dns name resolution for container name. This is a nice podman advantage feature.
apt install -y jq curl openssl s3cmd podman podman-compose aardvark-dns python3-certbot-nginx rclone
systemctl disable nginx
systemctl stop nginx	# in case the certbot-nginx dependency started nginx...

mkdir -p ~/.config/rclone
cat > ~/.config/rclone/rclone.conf <<EOF
[seaweedfs]
type = s3
provider = Other
endpoint = https://$DNS_NAME
access_key_id = $access_key
secret_access_key = $secret_key
EOF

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
bucket_location = $s3_region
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

cd $INIT_DIR
cat > .env<<EOF
SEAWEEDFS_VERSION=4.47
SCALITY_ACCESS_KEY_ID=$access_key
SCALITY_SECRET_ACCESS_KEY=$secret_key
S3_HOSTNAME=$DNS_NAME
S3_REGION=$s3_region
TLS_CERT=/etc/letsencrypt/live/${DNS_NAME}/fullchain.pem
TLS_KEY=/etc/letsencrypt/live/${DNS_NAME}/privkey.pem
EOF

cat > s3.json<<EOF
{
  "identities": [
    {
      "name": "admin",
      "credentials": [
        {
          "accessKey": "$access_key",
          "secretKey": "$secret_key"
        }
      ],
      "actions": ["Admin", "Read", "Write", "List", "Tagging"]
    }
  ]
}
EOF

# htpasswd -b -c ./htpasswd admin "$INIT_ADMIN_PASS"
echo > htpasswd "admin:$(openssl passwd -apr1 "$INIT_ADMIN_PASS")"

mkdir -p localData
podman compose up -d
sleep 5
podman compose logs -n	# no -f here, so that we can continue
echo ==========

bucket=demo
set -x

s3cmd --dump-config | grep -E '(host_|access_key|secret)'
s3cmd ls	# just test if we can connect.
s3cmd mb s3://$bucket
s3cmd put nginx.conf docker-compose.yaml s3://$bucket	# small files
s3cmd put /boot/initrd* /boot/vmlinuz* s3://$bucket	# big files
s3cmd du s3://$bucket					# seaweedfs makes s3cmd explode, when using du without a bucket.
s3cmd la

rclone lsd seaweedfs:demo
rclone size seaweedfs:demo

curl -s -k https://admin:$INIT_ADMIN_PASS@$DNS_NAME/admin/cluster/status | jq

