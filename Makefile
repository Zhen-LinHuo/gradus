# coreutils: the install step runs mkdir/chmod/cp, as it does on the medium.
GUILE = guix shell --pure -q guix guile coreutils -- guile
# gnutls: the TLS tests need the bindings and certtool, nothing else does.
GUILE_TLS = guix shell --pure -q guix guile coreutils gnutls -- guile

# Reader gate: every .scm file must survive a full read.  A missing or extra
# parenthesis is caught here, with an exact line number, before any test runs.
check-parens:
	@$(GUILE) --no-auto-compile scripts/check-syntax.scm $(shell git ls-files "*.scm")

.PHONY: check check-parens walkthrough webwalk iso vm-install vm-clean site site-deploy FORCE

check: check-parens
	$(GUILE) -L . tests/script.scm
	$(GUILE) -L . tests/version.scm
	$(GUILE) -L . tests/answers.scm
	$(GUILE) -L . tests/fs.scm
	$(GUILE) -L . tests/package-groups.scm
	$(GUILE) -L . tests/selection.scm
	$(GUILE) -L . tests/storage.scm
	$(GUILE) -L . tests/install.scm
	$(GUILE) -L . tests/wizard.scm
	$(GUILE) -L . tests/wizard-set.scm
	$(GUILE) -L . tests/pages.scm
	$(GUILE) -L . tests/table-wire.scm
	$(GUILE) -L . tests/server.scm
	$(GUILE) -L . tests/transcript.scm
	$(GUILE) -L . tests/web-shapes.scm
	$(GUILE) -L . tests/controls.scm
	$(GUILE) -L . tests/summary.scm
	$(GUILE) -L . tests/profile.scm
	$(GUILE) -L . tests/live.scm
	$(GUILE) -L . tests/render.scm
	$(GUILE) -L . tests/review.scm
	$(GUILE) -L . tests/serialize.scm
	$(GUILE_TLS) -L . tests/tls.scm
	@echo 'checking that the front-end loads'
	guix shell --pure -q guix guile guile-ncurses -- guile -L . -c '(use-modules (gradus tui))'

# The wizard under a pty, in validation mode: every page, every check,
# nothing written.  Safe to run on any host.
walkthrough:
	python3 scripts/rig/pty-walk.py

# The web front end over real sockets: what the console prints, what the
# loopback listener serves, and what the LAN listener refuses until paired.
webwalk:
	python3 scripts/rig/web-walk.py

# The documentation site: both languages.  The environment is provided by
# whoever runs this — `guix shell -m guix.scm -- make site` — and this file
# does the automation.  The CI workflow runs exactly these two targets, so
# what is built on a push to main is what `make site` builds here.
SITE = env UV_PYTHON_DOWNLOADS=never uv run --locked

site:
	$(SITE) mkdocs build --strict

# Publish.  The version comes from the architecture document, so there is one
# place that says what the product is called.
site-deploy:
	$(SITE) mike deploy --push --update-aliases \
	  $$(sed -n 's/.*Product version: \*\*\([0-9.]*\)\*\*.*/\1/p' docs/architecture.md) latest
	# mike owns the version directory; the root is the front door and is
	# rebuilt from the version just published, so /en/ and /zh/ are peers
	# there and every page comes from the current build.
	git fetch origin gh-pages
	mkdir -p .build
	rm -rf .build/pages-worktree
	git worktree add --force .build/pages-worktree origin/gh-pages
	./scripts/publish-root.sh .build/pages-worktree \
	  $$(sed -n 's|^site_url: ||p' mkdocs.yml)
	cd .build/pages-worktree && git add -A && \
	  { git diff --cached --quiet || \
	    git -c user.name=gradus-docs -c user.email=gradus-docs@localhost \
	      commit -m "rebuild the published root"; } && \
	  git push origin HEAD:gh-pages
	git worktree remove --force .build/pages-worktree

# The live medium.  Embeds the source tree from .build/gradus-src.tar.gz.
#
# SUBSTITUTE_URLS APPENDS to Guix's default substitute list rather than
# replacing it: a mirror in a country where the build farm is slow, a private
# cache on a build host, an additional source the operator trusts.  Appending
# is what keeps the fallback — if the added mirror is unreachable, Guix still
# tries the official hosts instead of failing on a list that no longer
# contains them.  An unset variable changes nothing.
DEFAULT_SUBSTITUTE_URLS = https://ci.guix.gnu.org https://bordeaux.guix.gnu.org
SUBSTITUTE_URLS ?=
iso: .build/gradus-src.tar.gz
	guix system image --image-type=iso9660 --image-size=9G \
	  --substitute-urls="$(DEFAULT_SUBSTITUTE_URLS) $(SUBSTITUTE_URLS)" \
	  conf/live.scm | tee .build/iso-path
	# Every build leaves a 650 MB image in the store, and the store does not
	# collect them on its own: eighty builds cost fifty gigabytes.  Keep the
	# one just made — the path .build/iso-path names — and drop the rest.
	# guix gc -D is what can remove a store item; rm cannot (the store is
	# root's).
	@current=$$(cat .build/iso-path); \
	 for iso in $$(ls /gnu/store/*image.iso 2>/dev/null); do \
	   [ "$$iso" = "$$current" ] || echo "$$iso"; \
	 done | xargs -r guix gc -D 2>/dev/null || true

# The DVD: the same installer, plus the closures of every system the guided
# wizard can produce, so any guided installation finishes without a network.
# It is large (the desktop environments alone are several gigabytes each) and
# is not published — build it here when you need it.
#
# No store cleanup here: the images are large, and deleting "the other image"
# would delete whichever of the two the operator still wants.
dvd: .build/gradus-src.tar.gz
	@mkdir -p .build
	# GUILE_LOAD_PATH=. : the DVD declaration renders the guided cases with
	# the installer's own modules, which guix system does not find on its own.
	# (-L . is not used: it makes guix load the repository's own top level,
	# with consequences that took a while to read.)
	env GUILE_LOAD_PATH=. guix system image --image-type=iso9660 --image-size=20G \
	  --substitute-urls="$(DEFAULT_SUBSTITUTE_URLS) $(SUBSTITUTE_URLS)" \
	  conf/live-dvd.scm | tee .build/dvd-path

# File names follow the distribution convention:
#   guix-system-gradus-<version>-x86_64-<type>.iso
# guix-system is the system these images install; gradus is the installer on
# them, and the version is gradus's — the two must not be confused, so the
# system leads and the version follows the name it belongs to.
# VERSION at the root is the product version (AGENTS.md).  gradus/version.scm
# reads the same file, so the two cannot drift apart again.
VERSION := $(shell cat VERSION)
IMAGE_STEM = guix-system-gradus-$(VERSION)-x86_64

netinst-iso: iso
	install -m 0644 "$$(cat .build/iso-path)" ".build/$(IMAGE_STEM)-netinst.iso"
	@echo ".build/$(IMAGE_STEM)-netinst.iso"

dvd-iso: dvd
	install -m 0644 "$$(cat .build/dvd-path)" ".build/$(IMAGE_STEM)-DVD.iso"
	@echo ".build/$(IMAGE_STEM)-DVD.iso"

# The archive follows the *contents* of the tree, not its file list.  Depending
# on `git ls-files` alone means an edit to a file that already exists never
# rebuilds the archive — and every ISO after it carries the previous code, so a
# fix ships silently missing.  The stamp is a hash of the tracked files.
SRC_STAMP = $(shell git ls-files -z 2>/dev/null | xargs -0 sha1sum 2>/dev/null | sha1sum | cut -c1-16)

.build/gradus-src.tar.gz: .build/src.stamp
	@mkdir -p .build
	tar czf $@ --exclude=.git --exclude=.build .

.build/src.stamp: FORCE
	@mkdir -p .build
	@echo '$(SRC_STAMP)' | cmp -s - $@ 2>/dev/null || echo '$(SRC_STAMP)' > $@

FORCE:

# One cell of the install matrix:  make vm-install FS=ext4 FW=bios
# (FS: ext4|btrfs|xfs — FW: bios|uefi; uefi needs OVMF=<firmware image>)
vm-install:
	scripts/rig/vm-install.sh $(FS) $(FW)

vm-clean:
	rm -rf .build/vm-*
