#! /bin/bash
#
# requires:
#	export HCLOUD_TOKEN=...
#	export HCLOUD_DNS_ZONE=jwqa.de	# or defaults to finding the zone by suffix match of the fqdn name.
#       know th eavailable types from hcloud server-type list
#
# blocks port UDP 111	apt purge rpcbind; systemctl disable --now rpcbind.service
#
# TODO: if option --help is present togehter with an init script, we should run the init script locally with --help and exit.
#

verbose=false	# true,false
detach=false	# true,false

default_hcloud_image=ubuntu-26.04
default_hcloud_type=cx23			# no longer available: cpx11, cpx21
default_hcloud_location=hel1			# '' default empty, to let hetzner choose, nbg1, hel1, ...
default_autostart_certbot=true			# set to false, to suppress default instalation of apache and certbot

usage_exit() {
  cat << EOF 1>&2
Usage:

	export HCLOUD_TOKEN=...
	export HCLOUD_DNS_ZONE=...		# or derived from DNS_NAME, if that is an FQDN
	export HCLOUD_SSHKEY_NAMES==...		# automatic authorized_keys for root account
	export DNS_NAME=...[-DATE]		# default: from script # DNS_NAME: ...
	export HCLOUD_TYPE=...			# default: from script # HCLOUD_TYPE: ... or '$default_hcloud_type'
	export HCLOUD_IMAGE=...			# default: from script # HCLOUD_IMAGE: ... or '$default_hcloud_image'
	export AUTOSTART_CERTBOT=false		# default: from script # AUTOSTART_CERTBOT: ... or '$default_autostart_certbot'
	export HCLOUD_LOCATION=...		# default: '$default_hcloud_location'
	export INIT_...				# all env variables starting with INIT_ are passed into env.sh (not impl.)
						# See also script # ENV_VARS: ... this can be used to prerequire some variables.

    Options:
	-n DNS_NAME
	--name DNS_NAME				# specify hostname FQDN or relative to HCLOUD_DNS_ZONE. Default: env var or from script # DNS_NAME: ....
	-t HCLOUD_TYPE
	--type HCLOUD_TYPE			# specify a type from 'hcloud server-type list'. Default: env var or from script # HCLOUD_TYPE: ....
	--detach | -d				# Detach after starting. Default: keep a root shell connected (via screen) after start up.
	--verbose | -v				# be more verbose
	--help | -h				# show this usage


    $(basename $0) [options] [init/]clamav[.sh]		# start a virus scanner machine
    $(basename $0) gitlab				# start a gitlab server
    $(basename $0) -n FQDN -d debian [args ...]		# start a simple debian machine (with apache and ssl-cert)
							# Parameters (starting with the script name) are passed via env variable "ARGS" into the machine.

    hcloud server-type list				# study available server types
    hcloud location list				# study available locations
    hcloud image list  -a x86 | grep '\(debian\|ubuntu\)'	# study available images

    # eventually...
    hcloud server list
    hcloud server create-image --type snapshot SERVER_NAME --description "SERVERNAME-DATE"
    hcloud server delete SERVER_NAME; hetzner_dns del SERVER_NAME
EOF
  if [ -n "$1" ]; then
    echo "" 1>&2
    echo "$1" 1>&2
  fi
  exit 1
}

while (($#)); do
  case "$1" in
    -n|--name)
      if [ -z "$2" ]; then
	usage_exit "ERROR: $1 requires a name argument."
      fi
      DNS_NAME="$2"
      shift 2
      ;;
    -t|--type)
      if [ -z "$2" ]; then
	usage_exit "ERROR: $1 requires a name argument. See: hcloud server-type list"
      fi
      HCLOUD_TYPE="$2"
      shift 2
      ;;
    -d|--detach)
      detach=true
      shift
      ;;
    -v|--verbose)
      verbose=true
      shift
      ;;
    -h|--help)
      usage_exit
      ;;
    -*)
      usage_exit "ERROR: $1 unknown option."
      ;;
    --)
      shift
      break
      ;;
    *)
      break
      ;;
  esac
done


script="${1:-}"
if [ -z "$script" ]; then
  usage_exit "ERROR: no startup script specified. Hint: Try 'debian'"
fi

if [ -z "$BASH_VERSION" ]; then
  echo 1>&2 "$0 ERROR: must run with bash, not with \$\$ = $(ps -p $$ -o comm=) ."
  exit 1
fi

if [ -z "$HCLOUD_TOKEN" ]; then
  echo 1>&2 "$0 ERROR: env variable HCLOUD_TOKEN is not set."
  echo 1>&2 "	Visit https://console.hetzner.com -> Select your Project -> Security -> API-Tokens -> Add ..."
  exit 1
fi
vers=$(hcloud version 2>/dev/null)
if [ -z "$vers" ]; then
  echo 1>&2 "$0 ERROR: hcloud comand is not installed correctly."
  echo 1>&2 "	Visit https://github.com/hetznercloud/cli/releases/latest"
  echo 1>&2 "	or try:	go install github.com/hetznercloud/cli/cmd/hcloud@latest"
  exit 1
fi

if [ -z "$HCLOUD_SSHKEY_NAMES" ]; then
  echo 1>&2 "$0 ERROR: env variable HCLOUD_SSHKEY_NAMES is not set."
  echo 1>&2 "see available keys with: hcloud ssh-key list"
  exit 1
fi


# sets global variable name and possibly also HCLOUD_DNS_ZONE
set_name_and_check_zone()
{
  name="$1"
  test -z "$name" && return

  if [ -z "$HCLOUD_DNS_ZONE" ]; then
    # we have no explizit zone name, try to match one.
    zones="$(hcloud zone list -o columns=NAME -o noheader)"
    if [ -z "$zones" ]; then
      echo 1>&2 "$0 ERROR: nothing found: hcloud zone list"
      exit 1
    fi
    $verbose && echo 1>&2 "Zones managed here:" $zones
    for z in $zones; do
      if [[ $name = *.$z ]]; then
        export HCLOUD_DNS_ZONE="$z"
      fi
    done
    if [ -z "$HCLOUD_DNS_ZONE" ]; then
      echo 1>&2 "$0 ERROR: $name is not an FQDN in:" $zones
      echo 1>&2 "Please give a full qualified domain name, or set HCLOUD_DNS_ZONE."
      exit 1
    fi
  fi
  name="${name%.$HCLOUD_DNS_ZONE}"	# strip the zone name, if included.	# hcloud server name may contain dots.
}

test -f "$script.sh" && script="$script.sh"

if [ ! -f "$script" ]; then
  mydir="$(dirname "$(readlink -f "$0")")"
  # user may or may not include .sh suffix or init/ prefix in the script name.
  test -f "$mydir/$script"    && script="$mydir/$script"
  test -f "$mydir/$script.sh" && script="$mydir/$script.sh"
  test -f "$mydir/init/$script"    && script="$mydir/init/$script"
  test -f "$mydir/init/$script.sh" && script="$mydir/init/$script.sh"
fi
if [ ! -f "$script" ]; then
  echo 1>&2 "$0 ERROR: could not find $script"
  echo 1>&2 " -- also tried $script.sh and $mydir/[init/]$script[.sh]"
  exit 1
fi

$verbose && echo "using $(readlink -f $script)"

# there is confusion between DNS_NAME and DNS_NAMES variable, users want DNS_NAME, but technically, it must be a list.
test -z "$DNS_NAMES" -a -n "$DNS_NAME" && export DNS_NAMES="$DNS_NAME"

# Extract some variables from the init script
# Values can contain blanks. A trailing comment and trailing whitespace is removed.
test -z "$HCLOUD_TYPE"  	&& HCLOUD_TYPE="$(      sed -ne "s@^#\s*HCLOUD_TYPE:\s*@@p"       $script | sed -e 's@#.*$@@' -e 's@\s*$@@')"
test -z "$HCLOUD_IMAGE" 	&& HCLOUD_IMAGE="$(     sed -ne "s@^#\s*HCLOUD_IMAGE:\s*@@p"      $script | sed -e 's@#.*$@@' -e 's@\s*$@@')"
test -z "$HCLOUD_LOCATION" 	&& HCLOUD_LOCATION="$(  sed -ne "s@^#\s*HCLOUD_LOCATION:\s*@@p"   $script | sed -e 's@#.*$@@' -e 's@\s*$@@')"
test -z "$DNS_NAMES"    	&& DNS_NAMES="$(        sed -ne "s@^#\s*DNS_NAME:\s*@@p"          $script | sed -e 's@#.*$@@' -e 's@\s*$@@')"
test -z "$AUTOSTART_CERTBOT"    && AUTOSTART_CERTBOT="$(sed -ne "s@^#\s*AUTOSTART_CERTBOT:\s*@@p" $script | sed -e 's@#.*$@@' -e 's@\s*$@@')"
test -z "$ENV_VARS_OPT"         && ENV_VARS_OPT="$(     sed -ne "s@^#\s*ENV_VARS_OPT:\s*@@p"      $script | sed -e 's@#.*$@@' -e 's@\s*$@@')"
test -z "$ENV_VARS"             && ENV_VARS="$(         sed -ne "s@^#\s*ENV_VARS:\s*@@p"          $script | sed -e 's@#.*$@@' -e 's@\s*$@@')"

for var in $(echo "$ENV_VARS" | tr ',' ' '); do
    if  [ -n "${!var}" ]; then
	DNS_NAMES=$(echo "$DNS_NAMES" | sed -e "s#\b$var\b#${!var}#g")
    else
	echo "ERROR: ENV_VARS: env variable ${var} is not set"
	echo "try:"
	echo "	 head -30 $script"
	exit 1
    fi
done

test -z "$HCLOUD_TYPE"    	&& HCLOUD_TYPE=$default_hcloud_type
test -z "$HCLOUD_IMAGE"   	&& HCLOUD_IMAGE=$default_hcloud_image
test -z "$HCLOUD_LOCATION" 	&& HCLOUD_LOCATION=$default_hcloud_location
test -z "$AUTOSTART_CERTBOT"	&& AUTOSTART_CERTBOT=$default_autostart_certbot
test -z "$DNS_NAMES" 		&& DNS_NAMES=$(echo "$HCLOUD_IMAGE-DATE" | tr '._' '-')
DNS_NAMES="$(echo "$DNS_NAMES" | sed -e "s@DATE@$(date +%Y%m%d)@g")"
set_name_and_check_zone "$(echo "$DNS_NAMES" | head -n1)"		# first element, if its a list.

## FIXME: that fails, if DNS_NAMES are already FQDNs
# DNS_NAMES may be newline separated. in FQDNS, We normalize that to whitespace separated
##
FQDNS="$(echo $DNS_NAMES | sed -e "s/\\S\\S*/&.$HCLOUD_DNS_ZONE/g")"

ssh_key_opts=''
for key in $(echo "$HCLOUD_SSHKEY_NAMES" | tr ',' ' '); do
  ssh_key_opts="$ssh_key_opts --ssh-key $key"
done

origin_label="$(echo "orgin=$(basename $0) $1" | tr ' /:.,;+-' '_')"	# only alpanumeric and _, sigh
hname="$(echo "$name" | tr ' /:,;+_' '-')"				# not strictly needed, but hostname looks better, this way.

if [ -n "$(hcloud server ip "$hname" 2>/dev/null)" ]; then
  echo 1>&2 "ERROR: a server named '$hname' already exists."
  echo 1>&2 "	Specify a different DNS_NAME or try:"
  echo 1>&2 "	hcloud server delete $hname"
  exit 1
fi

# let's create without ipv6, they count against my ip address limit of 20. and I don't need them.
set -x
hcloud server create --without-ipv6 --type "$HCLOUD_TYPE" --location "$HCLOUD_LOCATION" --label "$origin_label" $ssh_key_opts --image "$HCLOUD_IMAGE" --name "$hname" || exit 1
set +x

ssh_opts="-o ConnectTimeout=10 -o CheckHostIP=no -o StrictHostKeyChecking=no -o PasswordAuthentication=no"

IPADDR="$(hcloud server ip "$hname")"
test -z "$IPADDR" && exit 1

IPV6ADDR="$(hcloud server ip -6 "$hname")"
# inspect server metadata, with a little retry, in case we get "hcloud: (server error)"
describe_json="$(hcloud server describe "$hname" -o json || { echo 1>&2 "retrying hcloud describe ..."; sleep 3;  hcloud server describe "$hname" -o json; } )"
HCLOUD_DATACENTER="$(   echo "$describe_json" | jq .datacenter.name -r)"
HCLOUD_SERVER_CORES="$( echo "$describe_json" | jq .server_type.cores -r)"
HCLOUD_SERVER_MEMORY="$(echo "$describe_json" | jq .server_type.memory -r)"
HCLOUD_SERVER_DISK="$(  echo "$describe_json" | jq .server_type.disk -r)"

# prepare dns names as early as possible
for dns in $DNS_NAMES; do
  dns="${dns%.$HCLOUD_DNS_ZONE}"	# strip the zone name, if included.
  # create or update
  (set -x; hcloud zone rrset set-records --record $IPADDR $HCLOUD_DNS_ZONE $dns A)
done

ssh-keygen -f ~/.ssh/known_hosts -R $IPADDR     # needed to make life easier later.
# StrictHostKeyChecking=no automatically adds new host keys and accepts changed host keys.
# maybe 'ssh -o UserKnownHostsFile=/dev/null' helps?

# It may take a while, until the server is ready for ssh connections. Poll that.
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 last; do
  to=5
  test "$i" -gt 10 && to=15
  sleep $to
  echo -n .
  timeout $to ssh $ssh_opts root@$IPADDR uptime && break
  if [ $i = last ]; then
    echo "$0 ERROR: cannot ssh into machine at $IPADDR -- tried multiple times."
    set -x
    hcloud server describe -o json "$hname" | jq .status
    exit 1
  fi
done

$verbose && echo "$IPADDR is ready."

full_command="$0 $*"
export DNS_NAME="$(echo "$FQDNS" | sed -e 's/\s.*$//' | head -n1)"	# first of all names, if multiple (space or newline separated)

# generate env.sh
env_sh="$(cat <<EOF
# generated by $full_command
export ARGS="$*"
export IPADDR=$IPADDR
export IPV6ADDR=$IPV6ADDR
export NAME=$name
export FQDNS="$FQDNS"
export DNS_NAME=$DNS_NAME
export HCLOUD_DNS_ZONE=$HCLOUD_DNS_ZONE
export AUTOSTART_CERTBOT=$AUTOSTART_CERTBOT
export HCLOUD_IMAGE=$HCLOUD_IMAGE
export HCLOUD_TYPE=$HCLOUD_TYPE
export HCLOUD_DATACENTER=$HCLOUD_DATACENTER
export HCLOUD_SERVER_CORES=$HCLOUD_SERVER_CORES
export HCLOUD_SERVER_MEMORY=$HCLOUD_SERVER_MEMORY
export HCLOUD_SERVER_DISK=$HCLOUD_SERVER_DISK
EOF
)"

for var in $(echo "$ENV_VARS,$ENV_VARS_OPT" | tr ',' ' '); do
  if  [ -n "$var" -a -n "${!var}" ]; then
    echo 1>&2 "ENV_VARS_OPT: importing $var"
    env_sh="$env_sh
export $var=\"${!var}\""
  fi
done

for kv in "$*"; do
   # all args with an = in the middle contribute to our env.
   if [ "${kv%%=*}" != "$kv" ]; then
     env_sh="$env_sh
export \"$kv\""
   fi
done

# echo "$env_sh"
# echo "Press Enter to continue"
# read a

extra_pkg_deb="screen git vim less curl wget ca-certificates multitail"
extra_pkg_fed="screen git vim less curl wget ca-certificates multitail"
extra_pkg_sus="screen git vim less curl wget ca-certificates iptables"
# for older ubuntu: apt-transport-https
if [ "$AUTOSTART_CERTBOT" == true ]; then
    extra_pkg_deb="$extra_pkg_deb certbot python3-certbot-apache tar apache2"
    extra_pkg_fed="$extra_pkg_fed certbot python3-certbot-apache tar httpd"
    extra_pkg_sus="$extra_pkg_sus python313-certbot python313-certbot-apache apache2"
fi

noclutter_deb() { grep -E -v "^(Preparing to|Get:|Selzypper install python313-certbotecting previously unselected|Setting up|Creating config|Created symlink|Processing triggers)"; }
noclutter_fed() { grep -E -v "^\s*(Installing|Verifying||\([1-9][0-9/]*\))\s*:"; }
noclutter_suse() { grep -E -v "^(Preloading: |Retrieving: )"; }


case "$HCLOUD_IMAGE" in
  ubuntu*|debian*)
    if [ -n "$extra_pkg_deb" ]; then
      ssh root@$IPADDR sh -s <<END | noclutter_deb
        export LC_ALL=C
        export DEBIAN_FRONTEND=noninteractive
        apt-get update
        apt-get upgrade -y
        apt-get install -y $extra_pkg_deb
END
    fi
    ;;
  fedora*|centos*|alma*)
    if [ -n "$extra_pkg_fed" ]; then
      ssh root@$IPADDR sh -s <<END | noclutter_fed
        export LC_ALL=C
	echo "skip_if_unavailable=True" >> /etc/dnf/dnf.conf || true
	yum install -y epel-release
        yum install -y $extra_pkg_fed
END
    fi
    ;;
  opensuse*)
    # must enable scp manually, what a gfreck.
    ssh root@$IPADDR bash -c '"set -x; echo Subsystem sftp internal-sftp >> /etc/ssh/sshd_config; systemctl reload sshd"'
    if [ -n "$extra_pkg_sus" ]; then
      ssh root@$IPADDR sh -s <<END | noclutter_suse
        export LC_ALL=C
	zypper in -y $extra_pkg_sus
END
    fi
    ;;
  *) echo 1>&2 "$0 WARNING: platform installer not implemented for $HCLOUD_IMAGE. Skipping package installation of $extra_pkg"
    sleep 5
    ;;
esac

# add a search domain to resolv.conf, so that short hostnames work.
# resolvconf -u also makes 'hostname --fqdn' work. WOW. (domainname does not.)
ssh root@$IPADDR "domainname '$HCLOUD_DNS_ZONE'"

## /etc/resolvconf/resolv.conf.d/* -- is this debian-13 only? Not needed:
#ssh root@$IPADDR "test -f /etc/resolvconf/resolv.conf.d/base && echo search \"$HCLOUD_DNS_ZONE\" >> /etc/resolvconf/resolv.conf.d/base"
#ssh root@$IPADDR "resolvconf -u"	# process the updated /base snippet into /etc/resolv.conf
## for hostname --fqdn' to work, /etc/hosts must have first FQDN, then short name in one line.
# 127.0.1.1 ${DNS_NAME} ${DNS_NAME%.$HCLOUD_DNS_ZONE}


# fix some some debian UX issues: enable mouse in vim, increase contrast
ssh root@$IPADDR "cat >> .vimrc" <<END
" syntax off
" avoid dark purple on black
highlight String ctermfg=46
highlight Number ctermfg=46
highlight Float ctermfg=46
" allow copy/paste
set mouse=
" avoid tabs in python
autocmd FileType python setlocal expandtab tabstop=4 shiftwidth=4 softtabstop=4
END

## Comfort Zone things:
# Dark blue for directories (01;34) does not work well on black background.

ssh root@$IPADDR "cat >> .bashrc" <<END
export LS_COLORS="\$LS_COLORS:di=01;36"
alias ll="ls -la"
export LC_ALL=C
export DEBIAN_FRONTEND=noninteractive
END

# Apache complains, if a) ServerName is NOT set globally, and b) (fedora) if there is no virtualhost on port 80
# (But ServerAlias must never be set globally.)
servername_conf="ServerName  $DNS_NAME
<VirtualHost _default_:80>
  ServerName  $DNS_NAME
  ServerAlias $(echo $FQDNS)
</VirtualHost>
"

# keep public port 111 closed.
ssh -t root@$IPADDR bash -c "'set +x; systemctl disable --now rpcbind.service 2>/dev/null'"	# just to be safe.
ssh -t root@$IPADDR bash -c "'set +x; for proto in udp tcp; do iptables -A INPUT -p \$proto --dport 111 -j DROP; done'"

if [ "$AUTOSTART_CERTBOT" == true ]; then
    # infuse a global servername to make apache happy. do not enable apache ssl, so that certbot can install a cert
    case "$HCLOUD_IMAGE" in
      ubuntu*|debian*)
        echo "$servername_conf" | ssh root@$IPADDR tee /etc/apache2/conf-available/servername.conf
        ssh -t root@$IPADDR bash -c "'set -x; a2enmod ssl setenvif; a2enconf servername; a2dissite default-ssl; systemctl restart apache2'"
	;;
      fedora*|centos*|alma*)
	echo "$servername_conf" | ssh root@$IPADDR tee /etc/httpd/conf.d/servername.conf
        ssh -t root@$IPADDR bash -c "'set -x; apachectl configtest; apachectl restart'"
	;;
      opensuse*)
	echo "<h1>$FQDNS</h1>" | ssh root@$IPADDR tee -a /srv/www/htdocs/index.html
        ssh -t root@$IPADDR bash -c "'set -x; firewall-cmd --add-service=http --add-service=https --permanent; firewall-cmd --reload'"
	echo "$servername_conf" | ssh root@$IPADDR tee /etc/apache2/conf.d/servername.conf
        ssh -t root@$IPADDR bash -c "'set -x; a2enflag SSL; a2enmod rewrite; apachectl configtest; systemctl enable apache2; systemctl restart apache2'"
	;;
    esac

    # just get something up and running. good for debugging apache chaos.
    # FIXME: the code here, does not really work reliably.
    # printf "FIXME: EARLY EXIT without patching apache config"
    # exit 0

    # infuse all dns names into the default-ssl.conf so that certbot does not ask questions.
    # ssh root@$IPADDR sed -i "'/<VirtualHost /a\		ServerAlias $(echo $FQDNS)'" /etc/apache2/sites-available/default-ssl.conf
    # ssh root@$IPADDR sed -i "'/<VirtualHost /a\		ServerName $DNS_NAME'" /etc/apache2/sites-available/default-ssl.conf

    le_backup="le-backup-$(echo "$DNS_NAME" | tr . -).tar.gz"
    if [ -z "$(find . -maxdepth 1 -type f -name "$le_backup" -mtime -2)" ]; then
       # we need a fresh certificate

       # install a letsencrypt certificate (with retry, DNS may not yet be ready...)
       # TODO: this install only works partially, when we have multiple domains in d_opts.
       d_opts="$(echo \ $FQDNS | sed -e 's/\s\b/ -d /g')"
       certbot_opts="--non-interactive -m qa@jwqa.de --no-eff-email --agree-tos --redirect --apache $d_opts"
       echo "+ certbot $certbot_opts"
       ssh root@$IPADDR certbot $certbot_opts || {
         echo "Oh, certbot failed?, let's wait 30sec and try again"
         sleep 5; echo .; sleep 5; echo .; sleep 5; echo .; sleep 5; echo .; sleep 5; echo .; sleep 5
         ssh root@$IPADDR certbot $certbot_opts || {
           echo "Oh, certbot failed again?, let's try with certonly, without installing into apache"
           ssh root@$IPADDR certbot certonly $certbot_opts
         }
       }

       # save the certificate for re-use...
       ssh root@$IPADDR tar zcf - /etc/letsencrypt > $le_backup 2>/dev/null
    else
       # we have a saved certificate for this name that we want to use.
       echo "Restoring cert from $le_backup ..."
       ssh root@$IPADDR tar zxf - -C / < $le_backup
       ssh root@$IPADDR "certbot certificates; certbot --non-interactive --apache install --cert-name $DNS_NAME; systemctl reload apache2"
    fi
fi

# transfer and run the intialization script on the target host.
init_dir="$(echo $script | sed -e 's/\.sh//')"
if [ -d "$init_dir" ]; then
  ssh root@$IPADDR "mkdir init"
  scp -r $init_dir root@$IPADDR:init || exit 1
  env_sh="$env_sh
INIT_DIR=/root/init/$(basename $init_dir)"
fi
echo "$env_sh" | ssh root@$IPADDR "cat > env.sh"
ssh root@$IPADDR "echo 'source ~/env.sh' >> .bashrc"
scp $script root@$IPADDR:INIT.bashrc || exit 1

ssh root@$IPADDR "cat >> .bash_history" <<END
cat INIT.bashrc
screen -D -R
END

if $detach; then
  ssh root@$IPADDR screen -L -d -m "bash -c 'source INIT.bashrc; exec bash'"
  echo ""
  echo "Hint: log in to this server with:"
  echo "	ssh -o 'StrictHostKeyChecking=no' root@$DNS_NAME"
else
  ssh -t root@$IPADDR screen -L -m "bash -c 'source INIT.bashrc; exec bash'"
fi

echo ""
echo "Hint: When you no longer need this server, you can remove it with:"
echo "	hcloud server delete $hname"
