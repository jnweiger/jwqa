#! /bin/bash
#
# HCLOUD_TYPE:  cpx11		# cpx11 2GB, cpx21 4GB, cpx41 8G
# HCLOUD_IMAGE: debian-13
#
source env.sh	# DNS_NAME

export LC_ALL=C
export DEBIAN_FRONTEND=noninteractive
apt purge -y apache2
# apt install -y nginx openssl ca-certificates certbot python3-certbot-nginx
if [ -n "$HCLOUD_DNS_ZONE" ]; then
  domainname "$HCLOUD_DNS_ZONE"
fi

key_id="s3user-key"
key_secret="$(tr -dc 'a-z0-9' < /dev/urandom | head -c 8)"

cd init/scality-s3-cloudserver
cat > .env<<EOF
SCALITY_ACCESS_KEY_ID=$key_id
SCALITY_SECRET_ACCESS_KEY=$key_secret
S3_HOSTNAME=$DNS_NAME
S3_REGION=us-east-1
TLS_CERT=/etc/letsencrypt/live/${DNS_NAME}/fullchain.pem
TLS_KEY=/etc/letsencrypt/live/${DNS_NAME}/privkey.pem
EOF

mkdir -p localData localMetadata
docker compose up -d
