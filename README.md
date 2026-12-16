# packages.facchini.eti.br

Linux package repositories for Miguel Facchini's software, served from the VPS at
https://packages.facchini.eti.br, one folder per software. Today it carries
[Kaladrius](https://github.com/facchini-miguel/kaladrius) (amd64). How to install each one is in
its own documentation ([Kaladrius](https://kaladrius-docs.facchini.eti.br/installation/linux-package));
this site only serves the packages.

| Path | What |
|---|---|
| `/<name>/deb` | apt repository: suite `stable`, component `main` |
| `/<name>/deb/<name>.sources` | its apt source (deb822, with the key inside), for `/etc/apt/sources.list.d/` |
| `/<name>/rpm` | dnf and zypper repository |
| `/<name>/rpm/<name>.repo` | its `.repo` file, for `/etc/yum.repos.d/` or `/etc/zypp/repos.d/` |
| `/facchini.asc` | the signing key of every repository (RSA 4096, fingerprint `9D3A 0438 FF6C 00F9 1CA1 A0AB A5C3 35B2 EB36 7ABA`) |
| `/versoes.txt` | the packages published |

Every folder, the home page included, is a listing of its files, like packages.microsoft.com, in the look of facchini.eti.br: the header with the logo and language flags (`pagina/cabecalho.html`), the style (`pagina/estilo.css`) and the language script (`pagina/idioma.js`) go inside each page. The home page also has a short welcome text (`pagina/boas-vindas.html`) saying the site is for package managers and pointing to facchini.eti.br, which lists every software and its documentation (each one's installation guide is there), so it needs no change when software is added. Each text exists in Portuguese, Spanish and English, and the page shows one: the one chosen with a flag (kept for every page), or else the browser's language, or else English. There is no other page.

## How it is built

`.github/workflows/publish.yml` runs when a software has a new release
([Kaladrius's CI](https://github.com/facchini-miguel/kaladrius/blob/main/.github/workflows/packages.yml)
starts it, with `only-new`), on every push, on a schedule and by hand. The schedule is only for a
release that did not start it: it asks for every hour, and GitHub runs it one to three times a day.

Kaladrius's CI starts it with a GitHub App that has Actions (read and write) here and nothing else: it
can run, cancel and disable workflows, but not write a file, a branch or a package, nor read the
signing key.

1. `baixar.sh` downloads into `pacotes/<name>/` the `.deb` and `.rpm` attached to each GitHub
   release of the projects it lists, each checked against its release's `SHA256SUMS`. Every
   version stays, so an older one can still be installed (`apt install kaladrius=0.54.0-1`).
2. With `only-new` and on the schedule, nothing is published when the list of packages is the one
   already online.
3. `construir.sh` copies `site/` (the key) and, for each software, builds the apt metadata
   (`apt-ftparchive`; `InRelease` and `Release.gpg` signed) and its `.sources`, signs every
   `.rpm` (`rpmsign`), builds the rpm metadata (`createrepo_c`; `repomd.xml.asc` signed) and
   writes its `.repo`. It refuses to run when the key in the `GPG_CHAVE_PRIVADA` secret is not
   the one in `site/facchini.asc`. Last, `/SHA256SUMS` lists every file of the result, the pages
   included, and `/SHA256SUMS.asc` signs it.

The signing key's private part exists only in the secret `GPG_CHAVE_PRIVADA` of the environment
`publish` and in the owner's offline backup. That environment accepts only the branch `main`, so a
workflow pushed to another branch does not get the key. It must not exist as a repository secret too:
every branch can read those. It is imported into a temporary GPG home that is deleted at the end.

4. The result, already signed, replaces the branch `publicado` (a single commit without history,
   so the repository does not grow with every version).
5. The run waits until the VPS serves it, and fails when it does not within 10 minutes.

## How it is served

On the VPS, in Dokploy (project **Packages**, [`deploy/`](deploy/)): a fetcher fetches the branch
`publicado` every 2 minutes and switches to a new commit at once (the old copy stays for clients
still reading it); nginx serves it behind Dokploy's Traefik. The VPS only ever receives signed
files: the private key never leaves GitHub, so a break-in on the VPS cannot sign packages. A new
release is online in about five minutes.

**The VPS serves only what the key signed, whole.** Before it switches, the fetcher checks
`SHA256SUMS.asc` with the public key of `deploy/compose.yml`, and that the copy has every file of
`SHA256SUMS`, unchanged, and nothing else. Anything else stays out and the current copy goes on being
served; a refused copy is checked again only once an hour. So writing to the branch `publicado` is
not enough to change a page, the key or an installation file: they change only by a pull request into
`main`. What it does not stop is putting back an older copy that the key did sign.
`tests/fetch.sh` tries each of these on every pull request. A new signing key changes
`site/facchini.asc` and `deploy/compose.yml` together.

### Changing the server side

What is in `deploy/` changes by a pull request. After the owner merges it, with every check green, the
VPS runs `deploy/setup.sh` by itself within a few minutes: it creates or updates the Compose in
Dokploy, deploys it and checks the repositories' files and the HTTPS certificate. The VPS asks
GitHub; GitHub never reaches it. The result goes to the owner's Discord, and Actions → **Aplicar** →
`tudo` runs it again after a failure (only the owner's runs count). By hand: `deploy/apply.sh` from a
machine with `ssh vps`.

Dependabot proposes the images' fixes every week, and `image-age.yml` holds a pull request whose
`deploy/compose.yml` brings an image published less than 7 days ago (the `skip-cooldown` label turns
it into a warning).

## Adding software

1. Add its GitHub repository to `PROJETOS` in `baixar.sh`; the repository's name becomes its
   folder. Its releases must attach amd64 `.deb` and `.rpm` packages and a `SHA256SUMS`.
2. In its documentation, the installation commands: download `/<name>/deb/<name>.sources` into
   `/etc/apt/sources.list.d/`, or `/<name>/rpm/<name>.repo` into `/etc/yum.repos.d/` (dnf) or
   with `zypper addrepo`.
