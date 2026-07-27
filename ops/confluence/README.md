# `confluence` — self-hosted git origin on srv1855007

Provisioning for the `confluence` project's own git infrastructure:

| Thing | Path |
| --- | --- |
| Host | `srv1855007` |
| Bare origin | `/home/jim/repos/confluence.git` |
| Working copy | `/home/jim/confluence` (remote `origin` → the bare repo) |

`setup-repo.sh` creates that layout, and re-running it repairs drift rather
than rebuilding. It never commits your files and never force-updates a working
tree you have uncommitted work in.

## Run it

Copy the script to the server and run it **as jim**:

```sh
scp ops/confluence/setup-repo.sh srv1855007:/tmp/
ssh srv1855007
chmod +x /tmp/setup-repo.sh

/tmp/setup-repo.sh --dry-run   # read what it will do
/tmp/setup-repo.sh             # do it
```

The script refuses to run unless `hostname -s` is `srv1855007` — writing to
`/home/jim/...` on the wrong box is the one mistake worth hard-stopping. Use
`--force-host` if you know better, or `--expect-host ''` to drop the check.

If you are logged in as someone else, `sudo -u jim /tmp/setup-repo.sh` — as
root the repos end up root-owned and jim can't push to them.

## What it does

1. **Bare origin.** Creates `/home/jim/repos/confluence.git` with `HEAD` on
   `main`, so a fresh `git clone` checks out the branch you expect. If the path
   already holds a bare repo it is left untouched; if it holds something that
   is *not* a bare repo the script aborts rather than guess.
2. **Deploy hook** (only with `--deploy-on-push`, see below).
3. **Working copy** at `/home/jim/confluence`, handling all three states:
   - **missing** → cloned from the bare repo;
   - **already a git repo** → adopted, with `origin` added or repointed at the
     bare repo (the old URL is printed before it is replaced);
   - **a directory of files with no `.git`** → `git init -b main` in place plus
     the remote. Your files are left *untracked* — what goes in the first commit
     is your call, and the script prints the `add`/`commit`/`push` line to
     finish it.

Then it prints verification commands and the next step for whichever state it
found.

## Push-to-deploy (`--deploy-on-push`) — off by default

Off because it is only correct for one of two setups, and the wrong one loses
work.

- **`/home/jim/confluence` is where you edit code**, pushing to the bare repo as
  your origin. This is the default reading of the layout above. **Do not** enable
  the hook: the deploy target and the source of truth are the same directory.
- **`/home/jim/confluence` is a deploy checkout** that should track whatever
  gets pushed from your laptop. Enable it:

  ```sh
  /tmp/setup-repo.sh --deploy-on-push
  ```

  Every push to `main` then fetches and checks out the new tip in the working
  copy. If that working copy has uncommitted changes the hook **skips the
  deploy** and says so on the pushing side instead of discarding them.

The hook carries a `managed-by:` marker. A pre-existing hook without that marker
stops the script; `--force-hook` replaces it and keeps a `.bak`. To turn
push-to-deploy back off, delete `/home/jim/repos/confluence.git/hooks/post-receive`.

## Cloning from your laptop

```sh
git clone srv1855007:/home/jim/repos/confluence.git confluence
```

That is an SSH clone against the same bare repo — you and the server's working
copy share one origin. Add the host to `~/.ssh/config` if `srv1855007` isn't
already resolvable:

```
Host srv1855007
  HostName <ip-or-fqdn>
  User jim
```

## Options

```
--bare PATH          bare origin repo          (default /home/jim/repos/confluence.git)
--work-tree PATH     working copy              (default /home/jim/confluence)
--branch NAME        default branch            (default main)
--remote NAME        remote name               (default origin)
--deploy-on-push     install the post-receive deploy hook
--force-hook         replace a foreign post-receive hook (keeps a .bak)
--expect-host NAME   hostname guard            (default srv1855007; '' disables)
--force-host         skip the hostname guard
--dry-run            print the plan, change nothing
```

Each also reads an environment variable of the same name in caps
(`BARE_REPO`, `WORK_TREE`, `BRANCH`, `REMOTE`, `EXPECT_HOST`).

## Verify

```sh
git -C /home/jim/confluence remote -v          # origin -> /home/jim/repos/confluence.git
git -C /home/jim/repos/confluence.git branch -a
git -C /home/jim/repos/confluence.git symbolic-ref HEAD   # refs/heads/main
```

## Undo

```sh
rm -rf /home/jim/repos/confluence.git          # destroys pushed history
git -C /home/jim/confluence remote remove origin
```

The working copy's own commits survive removing the remote; deleting the bare
repo does not.
