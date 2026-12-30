# tests/lib/sen-stamp-key.sh — a THROWAWAY key for the signed sen-stamp (Flow 9358f391), sourced by the suites that
# feed scripts/pr-merge.sh a stamp. Never the lead's key: the key is made fresh in the caller's own temp dir.
#
#   sen_stamp_key DIR          make DIR/key (ed25519, no passphrase) and DIR/allowed (its allowed_signers line,
#                              namespace sen-stamp); export DREAMTEAM_STAMP_SIGNERS=DIR/allowed for pr-merge.sh
#                              and an empty DREAMTEAM_TRAIN_FREEZE_DIR=DIR/train-freeze: pr-merge.sh refuses without
#                              one, and a suite must never read the fleet's real markers (Flow 7d8ce926)
#   sen_stamp_sig REPO N SHA [KEY]   the token over "sen-stamp v1 <repo>#<N> <sha>" (repo and sha lower-cased)
#   sen_stamp REPO N SHA [KEY]       the whole comment body scripts/lead-stamp --sen-stamp posts:
#                                      sen-stamp: <sha>
#                                      sen-stamp-sig: v1 <token>
sen_stamp_key() {
  local d=$1 kt kb
  mkdir -p "$d" && chmod 700 "$d" || return 1
  ssh-keygen -q -t ed25519 -N '' -C throwaway-sen-stamp -f "$d/key" </dev/null >/dev/null 2>&1 || return 1
  read -r kt kb _ < "$d/key.pub" || return 1
  printf 'lead-stamp@realm namespaces="sen-stamp" %s %s\n' "$kt" "$kb" > "$d/allowed" || return 1
  SEN_STAMP_KEY=$d/key
  mkdir -p "$d/train-freeze" || return 1
  export DREAMTEAM_STAMP_SIGNERS=$d/allowed DREAMTEAM_TRAIN_FREEZE_DIR=$d/train-freeze
}

sen_stamp_sig() {
  local repo=${1,,} n=$2 sha=${3,,} key=${4:-$SEN_STAMP_KEY} m
  m=$(mktemp "$(dirname "$key")/msg.XXXXXX") || return 1
  printf 'sen-stamp v1 %s#%s %s' "$repo" "$n" "$sha" > "$m"
  if ! ssh-keygen -q -Y sign -f "$key" -n sen-stamp "$m" </dev/null >/dev/null 2>&1; then rm -f -- "$m" "$m.sig"; return 1; fi
  grep -v -- '-----' "$m.sig" | tr -d '\n'
  rm -f -- "$m" "$m.sig"
}

sen_stamp() {
  local tok
  tok=$(sen_stamp_sig "$@") && [ -n "$tok" ] || return 1
  printf 'sen-stamp: %s\nsen-stamp-sig: v1 %s\n' "${3,,}" "$tok"
}
