#! /bin/bash
#
# HCLOUD_TYPE:  cpx02		# cpx02 1GB, cpx21 4GB, cpx41 8G
# HCLOUD_IMAGE: debian-13
# DNS_NAME: garage-DATE
# DNS_NAME: demo.web.garage-DATE
# ENV_VARS: INIT_ADMIN_PASS
#
source env.sh	# DNS_NAME, INIT_DIR

apt purge -y apache2
# with aardvark-dns, we get dns name resolution for container name. This is a nice podman advantage feature.
apt install -y jq curl openssl s3cmd podman podman-compose aardvark-dns python3-certbot-nginx rclone
systemctl disable nginx
systemctl stop nginx	# in case the certbot-nginx dependency started nginx...

cd $INIT_DIR
cat > .env<<EOF
GARAGE_VERSION=v1.0.1
S3_HOSTNAME=$DNS_NAME
TLS_CERT=/etc/letsencrypt/live/${DNS_NAME}/fullchain.pem
TLS_KEY=/etc/letsencrypt/live/${DNS_NAME}/privkey.pem
EOF

rpc_secret="$(openssl rand -hex 32)"
admin_token="$(openssl rand -hex 32)"

cat > garage.toml<<EOF
metadata_dir = "/var/lib/garage/meta"
data_dir = "/var/lib/garage/data"

replication_factor = 1        # single node; 3 for production clusters

rpc_bind_addr = "[::]:3901"
rpc_public_addr = "127.0.0.1:3901"
rpc_secret = "$rpc_secret"

[s3_api]
s3_region = "garage"
api_bind_addr = "[::]:3900"
root_domain = ".$DNS_NAME"        # optional: path-style AND vhost-style

[s3_web]
bind_addr = "[::]:3902"
root_domain = ".$DNS_NAME"
index = "index.html"

[admin]
api_bind_addr = "[::]:3903"
admin_token = "$admin_token"

[sled]
sled_compression = false
EOF

# htpasswd -b -c ./htpasswd admin "$INIT_ADMIN_PASS"
echo > htpasswd "admin:$(openssl passwd -apr1 "$INIT_ADMIN_PASS")"

mkdir -p data meta
podman compose up -d
sleep 5
podman compose logs -n 2>&1 | grep -v ': Ring not yet ready'	# no -f here, so that we can continue
echo ==========

garage() { podman compose exec garage /garage "$@"; }
export PODMAN_COMPOSE_WARNING_LOGS=false
echo >> ~/.bashrc 'garage() { cd ~/init/garage; podman compose exec garage /garage "$@"; }'
echo >> ~/.bashrc 'export PODMAN_COMPOSE_WARNING_LOGS=false'

set -x
## garage separates static configuration from from "dynamic configuration".
#  static goes in the toml file, but "dynamic" requires manual babysitting after boot:
garage status
# ==== HEALTHY NODES ====
# ID                Hostname  Address         Tags  Zone  Capacity          DataAvail
# d102df3a46164952  garage    127.0.0.1:3901              NO ROLE ASSIGNED
garage node id 2>/dev/null
# d102df3a46164952b120e98cd85fea479a0ce93cabbeec264df7aa576eeaea03@127.0.0.1:3901
nodeid=$(garage status | tail -1 | sed -e 's/ .*$//')
garage layout assign -z dc1 -c 10G $nodeid
garage layout apply --version 1

bucket=demo

garage key create s3cmd-key
garage bucket create $bucket
garage bucket allow --read --write --owner $bucket --key s3cmd-key
# admin can create buckets here, but we can also delegate create bucket to a key.
garage key allow --create-bucket s3cmd-key

set +x
echo ==========
podman compose logs -n 2>&1 | grep -v ': Ring not yet ready'	# no -f here, so that we can continue


access_key=$(garage key info s3cmd-key --show-secret | sed -n -e 's/^Key ID: //p')
secret_key=$(garage key info s3cmd-key --show-secret | sed -n -e 's/^Secret key: //p')

## without a region, rclone explodes with
# error listing: AuthorizationHeaderMalformed: Authorization header malformed, unexpected scope: 20261210/us-east-1/s3/aws4_request
#       status code: 400, request id: , host id: 
mkdir -p ~/.config/rclone
cat > ~/.config/rclone/rclone.conf <<EOF
[garage]
type = s3
provider = Other
endpoint = https://$DNS_NAME
access_key_id = $access_key
secret_access_key = $secret_key
region = garage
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
bucket_location = garage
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

set -x

s3cmd --dump-config | grep -E '(host_|access_key|secret)'
s3cmd ls	# just test if we can connect.
s3cmd mb s3://$bucket
s3cmd put nginx.conf docker-compose.yaml s3://$bucket	# small files
s3cmd put /boot/initrd* /boot/vmlinuz* s3://$bucket	# big files
s3cmd du s3://$bucket					# seaweedfs makes s3cmd explode, when using du without a bucket.
s3cmd la

rclone lsd garage:
rclone size garage:

