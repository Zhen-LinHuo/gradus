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
	$(GUILE) -L . tests/channels.scm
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
	@echo 'checking that the front end compiles clean'
	guix shell --pure -q guix guile guile-ncurses bash -- sh scripts/check-front-end.sh

# The console wizard end to end: every page in order, a plan printed, and
# nothing written.  The two wireless walks need a wireless interface; where
# the host has none they say so and pass, because a page that cannot be
# reached on this machine is not a page this machine can test.
# `--eap` walks the 802.1X form the wireless page opens under wpa-eap.
# The last line captures the review page's pane and asserts on it: the pty
# transcript is a byte stream, and two strings adjacent in it are not
# adjacent on screen, so the summary-against-menu overlap is only provable
# by looking at the screen.  It needs tmux and says so when there is none.
walkthrough:
	python3 scripts/rig/pty-walk.py
	python3 scripts/rig/pty-walk.py --wireless
	python3 scripts/rig/pty-walk.py --eap
	python3 scripts/rig/review-screen.py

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

# The three parts of a release: the source tree, the channel declaration that
# pins it, and the network-install image.  The DVD is not published — it is
# several gigabytes of packages that a substitute server serves for free — so
# what the release offers is the command to build one.
#
# CAPSA_COMMIT comes from the channel repository at release time rather than
# from a constant here, because a constant is exactly what drifts.
CAPSA_URL ?= https://github.com/Zhen-LinHuo/capsa
CAPSA_COMMIT ?=
CAPSA_INTRO ?= a35d5ddf0b14149a3f61a93347de3901d0600bb4
CAPSA_FPR ?= B0F3115E1443673010CE91647C403CA2E7B6861C

release-assets: netinst-iso
	@test -n "$(CAPSA_COMMIT)" || \
	  { echo "CAPSA_COMMIT is required: the channel declaration must pin a commit" >&2; exit 1; }
	install -m 0644 .build/gradus-src.tar.gz ".build/gradus-$(VERSION)-src.tar.gz"
	sed -e 's|@CAPSA_URL@|$(CAPSA_URL)|' \
	    -e 's|@CAPSA_COMMIT@|$(CAPSA_COMMIT)|' \
	    -e 's|@INTRO@|$(CAPSA_INTRO)|' \
	    -e 's|@FPR@|$(CAPSA_FPR)|' \
	    release/channels.scm.in > ".build/gradus-$(VERSION)-channels.scm"
	cd .build && sha256sum \
	  "gradus-$(VERSION)-src.tar.gz" \
	  "gradus-$(VERSION)-channels.scm" \
	  "$(IMAGE_STEM)-netinst.iso" > "gradus-$(VERSION)-SHA256SUMS"
	@echo "release assets:"
	@ls -l .build/gradus-$(VERSION)-*

# A person signing a release runs this; CI does not hold the key.
sign-release: release-assets
	cd .build && for f in gradus-$(VERSION)-SHA256SUMS \
	                       gradus-$(VERSION)-channels.scm; do \
	  gpg --armor --detach-sign "$$f"; done

# The archive follows the *contents* of the tree, not its file list.  The stamp
# is a hash of every file the archive itself will carry: a file edited since
# the last stamp rebuilds it, and an ISO after it can no longer carry the
# previous code.  Content, not `git ls-files` — that list changes only when a
# file is added, committed or removed, so an uncommitted edit (or a tree that
# was unpacked from an archive and never touched git at all, which is how a
# test rig reaches another host) would rebuild nothing and every later ISO
# would silently ship the old code.  The list excludes .build and .git: both
# are excluded from the tarball too, so what the stamp covers is what the
# archive holds.
# The list goes through a file rather than an argument list: the tree is
# thousands of files long and `sh -c "sha1sum ..."' hits ARG_MAX.
SRC_FIND = find . -type f \
  -not -path './.build/*' -not -path './.git/*' \
  -not -name '*.pyc' -not -path '*/__pycache__/*' \
  -not -name '.DS_Store' -print0 | sort -z

SRC_STAMP = $(shell $(SRC_FIND) | xargs -0 sha1sum 2>/dev/null | sha1sum | cut -c1-16)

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
