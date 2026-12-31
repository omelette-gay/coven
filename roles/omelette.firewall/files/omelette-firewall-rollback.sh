#!/bin/bash
# Goes back to the last rules that were confirmed to work, or to none if there aren't any
set -euo pipefail

if [ -f /etc/omelette-firewall/rules.nft ]; then
  nft -f /etc/omelette-firewall/rules.nft
else
  nft delete table inet omelette_firewall
fi
echo "The new firewall rules weren't confirmed, so they've been removed"
