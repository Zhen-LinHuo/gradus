# coreutils: the install step runs mkdir/chmod/cp, as it does on the medium.
GUILE = guix shell --pure -q guix guile coreutils -- guile

# Reader gate: every .scm file must survive a full read.  A missing or extra
# parenthesis is caught here, with an exact line number, before any test runs.
check-parens:
	@$(GUILE) -c '(use-modules (ice-9 rdelim)) (define (check f) (catch #t (lambda () (call-with-input-file f (lambda (p) (let lp () (unless (eof-object? (read p)) (lp))))) #t) (lambda args (format (current-error-port) "FAIL: ~a~%" f) #f))) (define failures 0) (for-each (lambda (f) (unless (check f) (set! failures (1+ failures)))) (cdr (command-line))) (exit (if (> failures 0) 1 0))' $(shell git ls-files "*.scm")

.PHONY: check check-parens walkthrough iso vm-install vm-clean site site-deploy

check: check-parens
	$(GUILE) -L . tests/script.scm
	$(GUILE) -L . tests/answers.scm
	$(GUILE) -L . tests/fs.scm
	$(GUILE) -L . tests/package-groups.scm
	$(GUILE) -L . tests/selection.scm
	$(GUILE) -L . tests/storage.scm
	$(GUILE) -L . tests/install.scm
	$(GUILE) -L . tests/wizard.scm
	$(GUILE) -L . tests/wizard-set.scm
	$(GUILE) -L . tests/pages.scm
	$(GUILE) -L . tests/server.scm
	$(GUILE) -L . tests/render.scm
	$(GUILE) -L . tests/review.scm
	$(GUILE) -L . tests/serialize.scm
	@echo 'checking that the front-end loads'
	guix shell --pure -q guix guile guile-ncurses -- guile -L . -c '(use-modules (gradus tui))'

# The wizard under a pty, in validation mode: every page, every check,
# nothing written.  Safe to run on any host.
walkthrough:
	python3 scripts/rig/pty-walk.py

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
iso: .build/gradus-src.tar.gz
	guix system image --image-type=iso9660 --image-size=9G conf/live.scm \
	  | tee .build/iso-path

.build/gradus-src.tar.gz: $(shell git ls-files 2>/dev/null)
	@mkdir -p .build
	tar czf $@ --exclude=.git --exclude=.build .

# One cell of the install matrix:  make vm-install FS=ext4 FW=bios
# (FS: ext4|btrfs|xfs — FW: bios|uefi; uefi needs OVMF=<firmware image>)
vm-install:
	scripts/rig/vm-install.sh $(FS) $(FW)

vm-clean:
	rm -rf .build/vm-*
