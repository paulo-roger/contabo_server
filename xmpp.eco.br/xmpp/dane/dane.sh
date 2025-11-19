#!/bin/bash

# Default debug off
debug=0

# Check for flags
while [[ $# -gt 0 ]]; do
  case $1 in
    -d|--debug)
      debug=1
      shift
      ;;
    -*)
      echo "Unknown option: $1"
      echo "Usage: $0 [-d|--debug] <env_file>"
      exit 1
      ;;
    *)
      # First non-option argument is the env file
      env_file="$1"
      shift
      ;;
  esac
done

# Check if env file was provided
if [ -z "$env_file" ]; then
  echo "Usage: $0 [-d|--debug] <env_file>"
  exit 1
fi

# Check if env file exists
if [ ! -f "$env_file" ]; then
  echo "Error: Env file '$env_file' not found"
  exit 1
fi

# Activate debug if flag is set
if [ $debug -eq 1 ]; then
  set -x
fi

# ativa “export automático”
set -a
# carrega o arquivo .env
. "$env_file"
# desativa auto-export
set +a

# Portas
ports="$xcport $xscport $xsport $xssport"

# Helper: header for API calls
AUTH_HDRS=(
  -H "X-Auth-Key: $auth_key"
  -H "X-Auth-Email: $auth_email"
  -H "Content-Type: application/json"
)

encoded_key=$(openssl pkey -pubout -outform DER -in $cert_folder/$domain/$domain.key | sha256sum - | cut -d' ' -f1)


cert_hash=$(curl -s "https://api.cloudflare.com/client/v4/zones/$zone_id/dns_records?type=TLSA&per_page=1" \
  "${AUTH_HDRS[@]}" \
  | jq -r \
    '.result[].content | split(" ")[3]' 
)

echo "Current key: $encoded_key | Old: $cert_hash"

if [[ -z "$subdomain" ]]; then
  host="$domain"
else
  host="$subdomain.$domain"
fi

# Function to create TLSA records
create_tlsa_records() {
  for port in $ports; do
  record_name="_${port}._tcp.${host}"
  echo "Creating TLSA record for port $port, name $record_name"
  
  curl -v -X POST "https://api.cloudflare.com/client/v4/zones/$zone_id/dns_records" \
    "${AUTH_HDRS[@]}" \
    -d '{
      "type": "TLSA",
      "name": "'"$record_name"'",
      "data": {
      "certificate": "'$encoded_key'",
      "matching_type": 1,
      "selector": 1,
      "usage": 3
      },
      "comment": "Inserted using dane.sh",
      "tags": [],
      "ttl": 3600
    }'
  echo "Created TLSA record for port $port"
  done
}

if [[ -z "$cert_hash" ]]; then
  echo "Nenhum registro encontrado"
  create_tlsa_records
  exit 0  # Exit with status code 0 (success)
elif [[ "$cert_hash" == "$encoded_key" ]]; then
  echo "Hashes match! No action required."
else
  echo "Hashes do not match."

  # 1. List existing TLSA records that match the pattern you want to remove
  #  We filter by name so we only remove relevant old records
  existing_ids=$(curl -s "https://api.cloudflare.com/client/v4/zones/$zone_id/dns_records?type=TLSA&per_page=10" \
  "${AUTH_HDRS[@]}" \
  | jq -r --arg host "$host" \
    '.result[] 
      | select(.name | test("_[0-9]+\\._tcp\\." + ($host))) 
      | .id'
  )

  # Delete them
  for rec_id in $existing_ids; do
  echo "Deleting old record ID: $rec_id"
  curl -s -X DELETE "https://api.cloudflare.com/client/v4/zones/$zone_id/dns_records/$rec_id" \
    "${AUTH_HDRS[@]}" \
    && echo "Deleted $rec_id"
  done
  create_tlsa_records
  exit 0  # Exit with status code 0 (success)
fi
