# shellcheck shell=bash
# AWS on the host: service_aws runs one command as the service user; step 0 installs the AWS CLI v2; uses rq, rq_ok, host_transport and the AWS_CLI_* settings.

service_aws() { # one aws command as the service user, which has no home of its own: the CLI must be able to write its cache; prints only the error
  local home why rc=0
  home="$(dirname "$(dirname "$PROFILE_FILE")")"
  why="$(rq sudo -n -u "$SERVICE_USER" env "HOME=$home" "AWS_CONFIG_FILE=$PROFILE_FILE" aws "$@" --region "$H_REGION" 2>&1 >/dev/null)" || rc=$?
  sed '/^[[:space:]]*$/d' <<<"$why" | tail -1
  return "$rc"
}

aws_version() { rq aws --version 2>/dev/null | sed -n -E 's#^aws-cli/([0-9.]+) .*#\1#p'; }

version_at_least() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; } # $1 >= $2

aws_cli_tools() { # installs the missing tools of AWS_CLI_TOOLS; a tool and its package are at the same position in the two lists
  local -a tools packages missing=()
  local i
  read -r -a tools <<<"$AWS_CLI_TOOLS"; read -r -a packages <<<"$AWS_CLI_TOOL_PACKAGES"
  for i in "${!tools[@]}"; do rq_ok command -v "${tools[$i]}" || missing+=("${packages[$i]}"); done
  [ "${#missing[@]}" -gt 0 ] || { log "aws-cli tools: already present ($AWS_CLI_TOOLS)"; return 0; }
  rq sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${missing[@]}" >/dev/null 2>&1 || { error "aws-cli: apt-get install failed for ${missing[*]}"; return 1; }
  log "aws-cli tools: installed ${missing[*]} (created)"
}

aws_cli_fetch() { # $1 = remote work dir, $2 = arch; downloads the zip and its signature
  local url="${AWS_CLI_URL//@ARCH@/$2}" f
  for f in "$url" "$url.sig"; do
    rq curl -fsSL --max-time "$AWS_CLI_DOWNLOAD_SECONDS" -o "$1/$(basename "$f")" "$f" || { error "aws-cli: download of $f failed"; return 1; }
  done
}

aws_cli_verify() { # $1 = remote work dir, $2 = zip name; the key must carry the pinned fingerprint and the signature must verify with it
  local keyfile="$SCRIPT_DIR/$AWS_CLI_KEY_FILE" gnupg="$1/gnupg" got
  [ -f "$keyfile" ] || { error "aws-cli: missing key file $keyfile"; return 1; }
  host_transport put "$keyfile" "$1/key.pub" || { error "aws-cli: upload of $AWS_CLI_KEY_FILE failed"; return 1; }
  rq mkdir -m 700 "$gnupg" && rq env "GNUPGHOME=$gnupg" gpg --batch -q --import "$1/key.pub" 2>/dev/null || { error "aws-cli: key import failed"; return 1; }
  got="$(rq env "GNUPGHOME=$gnupg" gpg --batch --with-colons --fingerprint 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')"
  [ "$got" = "$AWS_CLI_KEY_FINGERPRINT" ] || { error "aws-cli: key fingerprint is '${got:-none}', expected $AWS_CLI_KEY_FINGERPRINT"; return 1; }
  rq env "GNUPGHOME=$gnupg" gpg --batch --status-fd 1 --verify "$1/$2.sig" "$1/$2" 2>/dev/null \
    | awk -v fp="$AWS_CLI_KEY_FINGERPRINT" '$2 == "VALIDSIG" && $NF == fp { ok = 1 } END { exit !ok }' \
    || { error "aws-cli: signature of $2 does not verify with the pinned key"; return 1; }
  log "aws-cli: signature of $2 verified with key $AWS_CLI_KEY_FINGERPRINT"
}

aws_cli_run_installer() { # $1 = remote work dir, $2 = zip name
  rq unzip -q -d "$1/x" "$1/$2" || { error "aws-cli: unzip failed"; return 1; }
  rq sudo -n "$1/x/aws/install" >/dev/null || { error "aws-cli: the vendor installer failed"; return 1; }
}

cmd_aws_cli() {
  local have arch work zip rc=0
  reachable aws-cli || return "$EXIT_FAIL"
  have="$(aws_version)"
  if [ -n "$have" ] && version_at_least "$have" "$AWS_CLI_MIN_VERSION"; then log "aws-cli: already installed $have (minimum $AWS_CLI_MIN_VERSION)"; return 0; fi
  aws_cli_tools || return "$EXIT_FAIL"
  arch="$(rq uname -m)"
  [ -n "$arch" ] || { error "aws-cli: cannot read the host architecture"; return "$EXIT_FAIL"; }
  work="$(rq mktemp -d -t "$REMOTE_TMP_PREFIX.XXXXXX")" && [ -n "$work" ] || { error "aws-cli: cannot make a work directory on the host"; return "$EXIT_FAIL"; }
  zip="$(basename "${AWS_CLI_URL//@ARCH@/$arch}")"
  { aws_cli_fetch "$work" "$arch" && aws_cli_verify "$work" "$zip" && aws_cli_run_installer "$work" "$zip"; } || rc=1
  rq rm -rf "$work"
  [ "$rc" -eq 0 ] || return "$EXIT_FAIL"
  have="$(aws_version)"
  if [ -n "$have" ] && version_at_least "$have" "$AWS_CLI_MIN_VERSION"; then log "aws-cli: installed $have (created)"
  else error "aws-cli: version after the install is '${have:-none}', minimum $AWS_CLI_MIN_VERSION"; return "$EXIT_FAIL"; fi
}
