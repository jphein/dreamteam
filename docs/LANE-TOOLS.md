# Lane tools: gh, gmail-fetch and plan-chat from a lane host

A lane that moves to a lane host still needs `gh`, `gmail-fetch` and `plan-chat`. Their credentials stay on the lead host.
One ssh key, made for this purpose only, lets a lane host run a narrow set of those tools' verbs on the lead host. Nothing
else can run through that key.

| Piece | Where it runs | What it does |
|---|---|---|
| `scripts/lane-tools-gate` | lead host, as the forced command of one `authorized_keys` line | decodes the call, allows or refuses it, logs it, starts the tool |
| `scripts/lane-tools-wrapper` | lane host, as `~/.local/bin/{gh,gmail-fetch,plan-chat}` (symlinks) | encodes the call and runs it over the key |
| `scripts/claude-pin.sh` | lead host | puts a lane host on the lead host's claude version |

## What the key grants

| Tool | Allowed verbs (argv[1]) | Refused |
|---|---|---|
| `gh` | `api`, with only the argument forms listed below | every other verb; `auth` above all (`gh auth token` prints the token); every flag and form not in the list below |
| `gmail-fetch` | read: `search thread attachments draft-info drafts`; draft: `draft draft-create draft-update` | every other verb (`label trash-draft attachment-save consent draft-attach draft-detach draft-restore` and anything unknown; there is no send verb, and the allowlist keeps it that way); `--attach --body --body-file --file --from --out` in every form, and every prefix of them (`--att`, `--bod`: argparse expands a prefix to the full flag) |
| `plan-chat` | `inbox show reply say prep typing question answered withdraw asked outcome asked-list status` | every other verb (`invite devices revoke delivery target bridge watch redact` and anything unknown) |

### `gh api`: an allowlist of exact forms

The gate parses `gh api`'s arguments itself and allows only these forms. It never splits a flag on `=` to guess what gh
will do: gh's flag parser reads `-F=k=@f` and `-iFk=@f` as `-F`, so a blocklist that parses differently would leak a
lead-host file.

| Form | Accepted values |
|---|---|
| one endpoint | a GitHub API path: `repos/o/r/…`, `/user`, `graphql`, with an optional `?query`. Never a URL or a host |
| `--paginate`, `-i`/`--include`, `--silent` | (no value) |
| `-X`/`--method` | `GET`, `POST`, `PATCH`, `PUT`, `DELETE` |
| `-f`/`--raw-field`, `-F`/`--field` | `key=value`; a `-F` value starting with `@` only as `@-` (stdin) |
| `-H`/`--header` | `Accept` or `X-GitHub-Api-Version`, on one line |
| `-q`/`--jq`, `-t`/`--template` | any text |
| `--input` | `-` (stdin) only |

Each value flag is written `-X V`, `--method V` or `--method=V`: a short flag is never joined to its value and never
clustered. Everything else refuses, including `--hostname`, `--cache` (a write on the lead host), `--verbose` and `-p`.

An endpoint with a `.` or `..` path segment refuses, whether it is written plainly or percent-encoded (`%2e%2e`): the
path is decoded before the check, so `repos/o/r/%2e%2e/x` cannot name a different endpoint than the one checked. An
encoded slash inside one segment, such as a branch name `feat%2Fx`, is fine.

- **No file arguments.** A file argument names a path on the lead host: a lane-host path means nothing there, and a
  lead-host path would leak that file. Content goes on stdin, which ssh passes through.
- **gmail-fetch takes no short option.** The installed gmail-fetch defines none a lane needs (only `-h`), so every short
  option refuses. An argument is a short option the way argparse decides it: one `-`, then a character that is not `-`,
  and no space. A search query such as `-in:spam from:a@example.com` holds a space, so it is a value and passes.
- **The gate alone decides.** The wrapper only encodes. It refuses locally only what it cannot send: an unknown tool
  name, a missing `client.conf`, no who variable. Every argument rule lives in the gate, so the two sides cannot drift.
- **Every call names its caller twice.**
  - `--key LABEL` is the gate's own argument, written in the `authorized_keys` line. The caller cannot change it, so it
    is **key-bound**: it says which key made the call.
  - `--as WHO` is required. It is the lane's name as the caller claims it: **caller-claimed**. It is exported to the
    tool as `ASK_WHO`, `GMAIL_FETCH_WHO` and `GH_PACED_WHO`. The wrapper sends the first of those three it finds set on
    the lane host, in that order, and refuses locally when none is set.
  - Both labels match `^[a-z0-9][a-z0-9-]{0,31}$`. A forced command that is not exactly `--key LABEL [--home DIR]`
    refuses every call. `--home` (an absolute directory) is for the tests; without it the home is the account's home
    from the password database, never `$HOME`.
- **Never a shell.** The wire format is `v1` followed by one urlsafe base64 item per argv word (padded). The gate decodes it
  and starts the tool with `execve`, so a `;`, a `$( )` or a quote in an argument is only data.
- **A built environment.** The tool's environment is built by the gate, never inherited: sshd can pass caller variables
  through `AcceptEnv` or `~/.ssh/environment`. The tool gets `HOME`, `PATH` (`<home>/.local/bin:/usr/local/bin:/usr/bin:/bin`),
  `LANG=C.UTF-8`, `USER`, `LOGNAME`, `XDG_RUNTIME_DIR` when `/run/user/<uid>` exists, and the three who variables.
  Nothing else: no `GH_TOKEN`, `GH_HOST`, `GH_CONFIG_DIR`, `XDG_CONFIG_HOME` or `LD_PRELOAD` from the caller.
- **Start-up variables refuse the call.** Building the tool's environment does not help if sshd hands a start-up variable
  to the gate itself: `LD_PRELOAD` loads code into the gate's own python. So the gate refuses, and names the variable,
  when its own environment holds any `LD_*`, `PYTHON*`, `BASH_FUNC_*` or `MALLOC_*` name, any of `BASH_ENV`, `ENV`,
  `SHELLOPTS`, `BASHOPTS`, `PS4`, `GCONV_PATH`, `GETCONF_DIR`, `GLIBC_TUNABLES`, `HOSTALIASES`, `LOCALDOMAIN`,
  `LOCPATH`, `NIS_PATH`, `NLSPATH`, `RESOLV_HOST_CONF`, `RES_OPTIONS`, `TZDIR`, or a `LANG`/`LC_*` value holding a `/`.
  Such a refusal means sshd is misconfigured (provisioning step 3). The gate runs as `python3 -I`, so no `PYTHON*`
  variable changes what it imports before the check. `LD_*` loaded by the dynamic linker before python starts is
  sshd's to stop; the refusal makes the misconfiguration show.
- **Fixed program paths.** Each tool's path comes from `~/.config/lane-tools/tools.conf` on the lead host
  (`gh=/abs/path` lines). There is never a PATH lookup. A missing entry refuses the call, and so do a relative path or a
  file that is not executable.

A refused call exits 126 with one line on stderr. An allowed call returns the tool's own exit status and output.

## The log

Every call, allowed or refused, is logged before the tool starts. The log is one JSON line per call in
`~/.local/state/lane-tools-gate/calls.log` on the lead host (dir 0700, file 0600, append only). Each directory on the way
is opened from its parent with `O_NOFOLLOW`, so a symlinked `.local`, `state` or log directory refuses. The log directory
must belong to the gate's user. The log must be a regular file of that user's, opened non-blocking, so a FIFO refuses at
once instead of hanging the call.

Each line carries:
- `time`, in UTC;
- `key`, key-bound (null only when the forced command lacks `--key`);
- `who`, caller-claimed (a refused call keeps a valid `--as`; null only when the call had none);
- `trust`: `{"who": "caller-claimed", "key": "key-bound"}`;
- `client`, the address from `SSH_CONNECTION`;
- `verdict` and `reason`;
- `argv`, the tool's argv without the `--as` pair, with each item cut at 2000 characters.

If the line cannot be written, the call is refused: nothing runs unlogged.

```
jq -c 'select(.verdict == "refused")' ~/.local/state/lane-tools-gate/calls.log | tail
```

## Provisioning a lane host

1. **Check the host keys first.** On the lane host, compare the lead host's host key fingerprint with
   `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` run on the lead host itself. Only then add it to `known_hosts`.
2. **Make a key for this purpose only.** On the lane host, run `ssh-keygen -t ed25519 -N '' -C lane-tools -f ~/.ssh/lane-tools`.
   Keep a copy of the private key in the agent vault, in an item named per lane host. The item names stay out of this
   repository.
3. **Install the gate on the lead host.**
   - Add one line to `~/.ssh/authorized_keys`, with the absolute path to the gate:

     ```
     restrict,command="/abs/path/to/dreamteam/scripts/lane-tools-gate --key <label>" ssh-ed25519 AAAA… lane-tools
     ```

     `<label>` names this key in every log line, for example the lane host's role. One key, one label.

     `restrict` turns off port, agent and X11 forwarding and the pty. `command=` means sshd runs the gate whatever the
     client sends.
   - Write `~/.config/lane-tools/tools.conf` (mode 0600) with one `name=/abs/path` line for each of `gh`, `gmail-fetch`
     and `plan-chat`.
   - Check what sshd lets a client pass: `sudo sshd -T | grep -iE '^(acceptenv|permituserenvironment)'`.
     `permituserenvironment` must read `no`, and `acceptenv` must name no pattern that matches an `LD_`, `PYTHON`,
     `BASH_ENV` or `BASH_FUNC_` name. The usual `LANG LC_* COLORTERM NO_COLOR` is fine; the gate still refuses a locale
     value that holds a `/`.
4. **Install the wrapper on the lane host.**
   - `ln -s /abs/path/to/dreamteam/scripts/lane-tools-wrapper ~/.local/bin/gh`, and the same for `gmail-fetch` and
     `plan-chat`. `~/.local/bin` must come before any real copy of those tools on PATH.
   - Write `~/.config/lane-tools/client.conf` with two lines:

     ```
     HOST=<ssh destination of the lead host>
     KEY=<path to the private key from step 2>
     ```
5. **Check the round trip.** On the lane host:
   - with `ASK_WHO` set to the lane's name, `gh api user --jq .login` answers;
   - with no who variable set, the wrapper refuses (exit 126) before ssh;
   - `gh auth token` is refused with exit 126;
   - the lead host's log has a line for each.
6. **Pin claude.** On the lead host, run `scripts/claude-pin.sh <lane-host> --dry-run`, then run it again without
   `--dry-run`. The dry run takes no lock and changes nothing. The real run:
   - takes the version from where the lead's `~/.local/bin/claude` symlink resolves (`readlink -f`). That must be a file
     directly inside `~/.local/share/claude/versions/`, named with a plain version;
   - refuses while a claude process runs on the target;
   - takes a lock on the target (`~/.local/share/claude/.pin.lock`, a directory). A held lock refuses, nothing changed.
     The lock is released on exit;
   - reads the target's current link under the lock, so a rollback puts back what another pin left, not what was there
     before it. A link that cannot be read (ssh fails) refuses: it is never taken for "no link";
   - keeps a `versions/<V>` already on the target only when its sha256 matches the lead's copy. Otherwise it copies the
     lead's bytes under a temporary name, checks the copy's sha256, then runs `chmod` and `mv`;
   - swaps the target's symlink atomically: a new symlink under a temporary name, then `mv -T`;
   - reads `claude --version` back. Its first word must be `<V>`;
   - once the swap has been sent, any failure, or an INT, TERM or HUP, puts the old link back and reads it back. The pin
     says "the old link is back" only when the readback matches; otherwise it says "COULD NOT restore" and exits 1.

## Revoking

Delete the one `authorized_keys` line on the lead host. That key then reaches nothing. The wrapper symlinks on the lane host
can stay; their calls fail at ssh (exit 255). Delete the vault item when the key is retired.

## Tests

- `tests/test-lane-tools-gate.sh` is hermetic: a private HOME, stub tools, and stub ssh, scp and pgrep.
- `tests/perturb-lane-tools-gate.sh` holds the mutants. Run it by hand, on a lane host.
