#!/bin/sh
# Rebuild the published root of gh-pages from the version mike just deployed.
#
# mike owns the version directory and the aliases between versions; it does
# not touch the root, which is the front door. The root had been left as a
# snapshot of an earlier build, so `/` served a page with no language
# switcher while `/zh/` served the current one — two languages that looked
# like two different sites.
#
# The root becomes a doorway instead: `/en/` and `/zh/` are peers onto the
# current build, `/` hands over to `/en/`, and a path that no longer resolves
# is redirected to its `/en/` equivalent rather than left to rot.
set -eu

worktree=${1:?usage: publish-root.sh WORKTREE SITE_URL}
site_url=${2:?usage: publish-root.sh WORKTREE SITE_URL}
base_path=$(printf '%s' "$site_url" | sed 's|^[a-z]*://[^/]*||; s|/$||')

cd "$worktree"

# Everything mike owns stays: the version directories, the aliases between
# them, and the two files it writes. Everything else is a snapshot of some
# earlier build and has to go.
for entry in * .[!.]*; do
  [ -e "$entry" ] || continue
  case "$entry" in
    .git|.nojekyll|versions.json) continue ;;
    [0-9]*) continue ;;
  esac
  if [ -L "$entry" ]; then
    case "$(readlink "$entry")" in
      [0-9]*) continue ;;          # mike's alias, e.g. latest -> 0.3.0
    esac
  fi
  rm -rf "$entry"
done

# Peers onto the current build. `latest` is mike's alias, so these follow
# every future deploy without being touched again.
ln -sfn latest en
ln -sfn latest/zh zh
ln -sfn latest/assets assets
ln -sfn latest/search search

cat > index.html <<EOF
<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <meta http-equiv="refresh" content="0; url=${base_path}/en/">
    <link rel="alternate" hreflang="en" href="${base_path}/en/">
    <link rel="alternate" hreflang="zh" href="${base_path}/zh/">
    <title>Gradus</title>
  </head>
  <body>
    <p><a href="${base_path}/en/">English</a> · <a href="${base_path}/zh/">中文</a></p>
  </body>
</html>
EOF

# GitHub Pages serves the root 404 for every missing path, so this is also
# how links to pages that have moved are repaired: anything that is not
# already under a language prefix is offered its /en/ equivalent once.
cat > 404.html <<EOF
<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Not found</title>
    <script>
      (function () {
        var prefix = "${base_path}/";
        var path = location.pathname;
        if (path.indexOf(prefix + "en/") === 0 || path.indexOf(prefix + "zh/") === 0) return;
        var rest = path.indexOf(prefix) === 0 ? path.slice(prefix.length) : path.replace(/^\\//, "");
        location.replace(prefix + "en/" + rest + location.search + location.hash);
      })();
    </script>
  </head>
  <body>
    <p><a href="${base_path}/en/">English</a> · <a href="${base_path}/zh/">中文</a></p>
  </body>
</html>
EOF

# The sitemap inside the version still points at the version's own addresses;
# publish one that matches the new structure. mike prefixes every URL with the
# version directory, so that prefix becomes /en/ (and /zh/ for the language).
version=$(readlink latest || true)
if [ -n "$version" ] && [ -f "latest/sitemap.xml" ]; then
  sed -e "s|${site_url}${version}/|${site_url}en/|g" \
      -e "s|${site_url}${version}|${site_url}en/|g" \
      -e "s|${site_url}en/zh/|${site_url}zh/|g" \
      latest/sitemap.xml > sitemap.xml
  gzip -9 -c sitemap.xml > sitemap.xml.gz
fi
