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

`.github/workflows/publish.yml` runs on every push, every hour and by hand:

1. `baixar.sh` downloads into `pacotes/<name>/` the `.deb` and `.rpm` attached to each GitHub
   release of the projects it lists, each checked against its release's `SHA256SUMS`. Every
   version stays, so an older one can still be installed (`apt install kaladrius=0.54.0-1`).
2. On the hourly run, nothing is published when the list of packages is the one already online.
3. `construir.sh` copies `site/` (the key) and, for each software, builds the apt metadata
   (`apt-ftparchive`; `InRelease` and `Release.gpg` signed) and its `.sources`, signs every
   `.rpm` (`rpmsign`), builds the rpm metadata (`createrepo_c`; `repomd.xml.asc` signed) and
   writes its `.repo`. It refuses to run when the key in the `GPG_CHAVE_PRIVADA` secret is not
   the one in `site/facchini.asc`.

The signing key's private part exists only in the repository secret `GPG_CHAVE_PRIVADA` and in
the owner's offline backup. It is imported into a temporary GPG home that is deleted at the end.

4. The result, already signed, replaces the branch `publicado` (a single commit without history,
   so the repository does not grow with every version).

## How it is served

On the VPS, in Dokploy (project **Packages**, [`deploy/`](deploy/)): a fetcher fetches the branch
`publicado` every 2 minutes and switches to a new commit at once (the old copy stays for clients
still reading it); nginx serves it behind Dokploy's Traefik. The VPS only ever receives signed
files: the private key never leaves GitHub, so a break-in on the VPS cannot sign packages. A new
release is online within the hour plus 2 minutes.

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
