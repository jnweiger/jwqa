#! /bin/bash

# HCLOUD_TYPE: cpx12		# cpx02 1GB (is too small for dnf!), cpx12 2GB, cpx22 4GB, cpx32 8G, cpx42 16G
# HCLOUD_IMAGE: opensuse-16

source env.sh
set -- $ARGS

export LC_ALL=C

