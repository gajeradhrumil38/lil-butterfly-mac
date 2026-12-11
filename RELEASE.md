# Publish a Butterfly update

The GitHub workflow creates one `Butterfly.app` download for Apple Silicon Macs. Intel Macs are not supported.

## Local development

```bash
swift run Butterfly
```

Create a local app bundle:

```bash
APP_VERSION=1.0.0 ./scripts/make_app_bundle.sh
```

## Choose the version number

- **Small fix** (`1.1.1` → `1.1.2`): users see only the menu bar dot and the Update menu item.
- **Main update** (`1.1.x` → `1.2.0`): users also get a butterfly card with **Update Now**, repeated a day later while not installed, three times at most.

## Publish

Commit the finished changes, then create and push a semantic version tag:

```bash
git tag v1.0.1
git push origin main --follow-tags
```

The workflow builds an arm64 app and publishes `Butterfly-1.0.1.zip`. Installed copies discover the release through **Check for Updates…**.

## Publish the website

In GitHub, open **Settings → Pages** and choose:

- Source: **Deploy from a branch**
- Branch: **main**
- Folder: **/docs**

The site will be available at:

`https://gajeradhrumil38.github.io/lil-butterfly-mac/`
