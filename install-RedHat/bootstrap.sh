#!/bin/bash

set -e

print_title "BOOTSTRAP"

package_installed iproute || yum -y install iproute
