;;; gradus/install.scm — the installation backend shared by every front-end.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(define-module (gradus install)
  #:use-module (ice-9 popen)
  #:use-module (ice-9 rdelim)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 regex)
  #:use-module (ice-9 string-fun)
  #:use-module (web client)
  #:use-module (web response)
  #:use-module (gradus utils)
  #:use-module (gradus fs)
  #:use-module (gradus selection)
  #:use-module (gradus storage)
  #:use-module (gradus render)
  #:use-module (gradus serialize)
  #:use-module (gradus answers)
  #:use-module (gradus config)
  #:use-module (gradus provenance)
  #:use-module (gradus channels)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:use-module (ice-9 format)
  #:use-module (guix build utils)
  #:export (mount-plan
            mountable-file-system?
            resolve-source
            install-config
            install-answers
            install-answers/alist
            prepare-answers/alist
            install-declaration!
            init-options
            run-pre-install!
            install-target-files!
            run-post-install!
            apply-proxy-environment
            restart-guix-daemon
            build-ca-bundle
            trust-certificates!
            nm-keyfile
            wpa-supplicant-conf
            live-join-command
            connect-live-network!
            nm-keyfile-value
            nm-keyfile-uuid
            emit-nm-wireless
            emit-nm-eap
            install-network-keyfile!))


(define (resolve-source source)
  "Turn LABEL=... into a device path: mount would resolve it through
/dev/disk/by-label, which only exists once udev has noticed the new
filesystem -- and an installer mounts seconds after mkfs.  findfs scans the
devices directly and needs no udev."
  (if (and (string? source) (string-prefix? "LABEL=" source))
      (let* ((port         (open-input-pipe (string-append (system-tool "findfs") " " source)))
             (line (read-line port))
             (status (close-pipe port)))
        (if (and (string? line) (string-prefix? "/dev/" line))
            line
            source))
      source))

;; How a flag Guix names as a symbol reaches mount(8).  file-system-flags
;; holds `bind-mount', `read-only' and friends, which mount does not know: it
;; wants `bind', `ro' and so on.
(define %mount-option-names
  '((read-only . "ro") (bind-mount . "bind") (no-suid . "nosuid")
    (no-dev . "nodev") (no-exec . "noexec") (no-atime . "noatime")
    (no-diratime . "nodiratime") (strict-atime . "strictatime")
    (lazy-time . "lazytime") (shared . "shared")))

(define (mount-option-tokens options flags)
  "The -o list for a file system with OPTIONS and FLAGS: the driver options
as the answers spelled them, plus every Guix flag mount(8) has a name for."
  (append (if (and (string? options) (not (string=? options "")))
              (list options)
              '())
          (filter-map (lambda (flag) (assoc-ref %mount-option-names flag))
                      (or flags '()))))

;; Guix's own %pseudo-file-system-types (gnu system file-systems).  Repeated
;; here rather than imported so this module stays independent of a Guix
;; variable that exists for validation, not for callers.
(define %pseudo-file-system-types
  '("9p" "binfmt_misc" "bpf" "cgroup" "cgroup2" "configfs" "debugfs"
    "devpts" "devtmpfs" "efivarfs" "fusectl" "hugetlbfs" "overlay"
    "proc" "securityfs" "sysfs" "tmpfs" "tracefs" "virtiofs" "xenfs"))

(define (mountable-file-system? fs)
  "True when FS is something the installer must mount to install into: a real
file system that holds the system's own files.

Guix's declaration carries two kinds of file systems that are not that.
A pseudo file system (devpts, tmpfs, efivarfs, debugfs) exists only while the
machine runs, and mounting it under the target creates files `guix system
init' then has to work around.  The immutable store is a bind of /gnu/store
onto itself that exists only to add `read-only' -- a hardening of the running
system, not a target to write into, and mounting it read-only is precisely
what made `guix system init' fail with `open-fdes: File exists'."
  (not (or (member (assoc-ref fs 'type) %pseudo-file-system-types)
           ;; `(/gnu/store . /gnu/store)' -- device equal to mount point.
           (let ((source (assoc-ref fs 'source))
                 (point (assoc-ref fs 'mount-point)))
             (and (string? source) (string=? source point))))))

(define (store-link-target fs root)
  "The partition root a gnu-directory bind names, or #f for any other entry.

FS is a bind of `<mount-point>/gnu' to /gnu, with its source spelled the way
the initrd sees it (`/root/...').  That layout is the gnu-directory mark's,
and it is the one arrangement where the bootloader needs help: Guix's GRUB
generator strips the `/gnu' mount point from the kernel path, so the file it
looks for inside the device is `/store/...' -- a path that exists only if the
partition's root carries a `store' symlink to `gnu/store'.  Returns that
partition's root under ROOT so the caller can make the link."
  (let ((point (assoc-ref fs 'mount-point))
        (source (assoc-ref fs 'source))
        (flags (assoc-ref fs 'flags)))
    (and (equal? point "/gnu")
         (memq 'bind-mount (or flags '()))
         (string? source)
         (string-prefix? "/root/" source)
         (let ((dir (string-drop source (string-length "/root"))))
           ;; `/root/data/gnu' -> `/data' -> <ROOT>/data
           (let ((mount-point (cond ((string-suffix? "/gnu" dir)
                                     (string-drop-right dir 4))
                                    (else #f))))
             (and mount-point
                  (not (string=? mount-point ""))
                  (string-append root mount-point)))))))

(define (link-stores plan root)
  "Give every gnu-directory partition the store symlink its bootloader needs.

Each marked partition gets `<root><mount-point>/store' pointing at `gnu/store'.
The link is relative so the partition stays readable from anywhere -- an
absolute one would name a path inside the running system's root, which is not
where GRUB reads it.  A partition that already carries the link (a hand-built
one, or a second install over the same data) is left alone."
  (for-each
   (lambda (fs)
     (let ((dir (store-link-target fs root)))
       ;; The link is made before `guix system init' runs, so `gnu/store' may
       ;; not exist yet: a dangling link is the point, since init creates the
       ;; directory it names.  Only the partition root has to be there.
       (when (and dir (file-exists? dir))
         (let ((link (string-append dir "/store")))
           ;; `lstat' rather than `file-exists?': the link is dangling until
           ;; init writes the store, and a second run must find it either way.
           (unless (false-if-exception (lstat link))
             (log-line "linking ~a -> gnu/store for the bootloader" link)
             (symlink "gnu/store" link))))))
   (assoc-ref plan 'file-systems)))

(define (mount-plan plan root)
  "Mount every file system in PLAN beneath ROOT, parents first, that has to be
mounted for the target to be written.  Return #t on success; raise on the
first failure that matters.

The plan is the declaration's own file-system list, which describes how the
installed system mounts itself at boot.  The installer wants something
narrower: the file systems the system's files live on.  `mountable-file-system?'
draws that line, and a file system the declaration marks `mount-may-fail?' is
logged rather than fatal."
  (for-each
   (lambda (fs)
     (let* ((point (assoc-ref fs 'mount-point))
            (source (assoc-ref fs 'source)))
       (if (not (mountable-file-system? fs))
           (log-line "skipping ~a on ~a: it belongs to the running system, not the target"
                     source point)
           (let* ((target (if (string=? point "/")
                              root
                              (string-append root point)))
                  (flags (assoc-ref fs 'flags))
                  (bind? (memq 'bind-mount (or flags '())))
                  ;; A bind's source is spelled the way the initrd sees it:
                  ;; Guix prefixes the target with the initrd root and never
                  ;; the source (gnu/build/file-systems.scm), so /root/data/gnu
                  ;; is that directory from the initrd's point of view.  This
                  ;; mounts under the target root, where the same directory is
                  ;; under ROOT instead -- passing the initrd's path to mount
                  ;; here would attach the bind to nothing and leave the target
                  ;; without a store.
                  (resolved (resolve-source
                             (if (and bind?
                                      (string? source)
                                      (string-prefix? "/root/" source))
                                 (string-append root (string-drop source 5))
                                 source)))
                  (type (assoc-ref fs 'type))
                  (options (assoc-ref fs 'options))
                  (may-fail? (assoc-ref fs 'may-fail?))
                  (tokens (mount-option-tokens options flags)))
             (mkdir-p target)
             ;; A bind's source is not its target: on a fresh partition the
             ;; directory it names is made here, because mount(8) attaches the
             ;; bind to nothing when the source is missing, and the target
             ;; would then be an empty directory where the store should be.
             ;; Only a source inside the target root is the installer's to
             ;; make -- one outside it is a path of the running system and
             ;; creating it would reach past the target entirely.
             (when (and bind? (string? resolved)
                        (string-prefix? root resolved))
               (mkdir-p resolved))
             (log-line "mounting ~a on ~a (~a~a)" resolved target type
                       (if bind? ", bind" ""))
             (let ((args (append (list "mount" "-t" (if bind? "none" type))
                                 (if (null? tokens)
                                     '()
                                     (list "-o" (string-join tokens ",")))
                                 (list resolved target))))
               (unless (zero? (apply run-command/stream args))
                 ;; A file system the declaration marks `mount-may-fail?' is
                 ;; one the kernel may not offer at all -- %efivars-file-system
                 ;; is mounted with that flag because a machine booted without
                 ;; EFI runtime has no efivarfs.  Raising here would abandon a
                 ;; target that is one pseudo file system away from complete.
                 (if may-fail?
                     (log-line "not mounting ~a on ~a: ~a is not available here"
                               resolved target type)
                     (error "mount failed" resolved target))))))))
   (assoc-ref plan 'file-systems))
  (link-stores plan root)
  #t)

(define (install-config config-file root)
  "Validate CONFIG-FILE and install it beneath ROOT."
  (log-line "==> [1/4] checking the declaration: ~a" config-file)
  (unless (zero? (run-command/stream "guix" "system" "build"
                                     "--dry-run" "--no-grafts" config-file))
    (exit +exit-validation+))
  (let ((os (load-configuration config-file)))
    ;; A previous attempt may have left the target mounted, or files behind in
    ;; it; guix's mount refuses a non-empty directory, and an installer must be
    ;; safe to run twice.
    (log-line "==> [2/4] clearing ~a" root)
    (system* "sh" "-c" (string-append "umount -R " root " 2>/dev/null || true"))
    (when (zero? (status:exit-val (system* "mountpoint" "-q" root)))
      (error "the target is still mounted; unmount it first" root))
    (when (file-exists? root)
      (unless (zero? (status:exit-val
                      (system* "sh" "-c"
                               (string-append "find " root
                                              " -mindepth 1 -maxdepth 1 -exec rm -rf {} +"))))
        (error "cannot empty the target directory" root)))
    ;; mkfs has just written a label; the /dev/disk/by-label link appears once
    ;; udev has looked at the device.  Without this, mounting by label fails
    ;; with "can't find LABEL=...".
    (system* "sh" "-c" "udevadm trigger --settle 2>/dev/null || true")
    (log-line "==> [2/4] mounting the target beneath ~a" root)
    (catch #t
      (lambda () (mount-plan (configuration-plan os) root))
      (lambda (key . args)
        (log-line "cannot prepare the target: ~a" args)
        (exit +exit-target+)))
    (log-line "==> [3/4] installing the system (downloads may take 10-30 minutes)")
    (unless (zero? (run-command/stream "guix" "system" "init" config-file root))
      (exit +exit-install+))
    (write-provenance root config-file "config" #f)
    (finish-target root)
    (log-line "==> [4/4] installed; declaration kept at ~a/etc/config.scm" root)))

;; Shut the target down after the last write.  Leaving it mounted shuts the
;; filesystem down uncleanly: on ext the journal stays unapplied, the free
;; counts in the superblock go stale, and GRUB can no longer read the
;; filesystem it is about to boot — it falls into rescue mode claiming
;; normal.mod is missing while the file sits right there.
;;
;; How a filesystem settles is its own business and its own tool: the row in
;; the capability table names the command (ext2/3/4 run e2fsck; btrfs and xfs
;; settle with the clean unmount alone, and btrfs check is a recovery tool
;; rather than a routine one).  A filesystem with no row is settled by the
;; unmount alone.
(define (target-mounts root)
  "Every filesystem mounted at or beneath ROOT, parents first, as
mount-point source type triples.  A target is more than its root: the ESP
is a child mount, and settling or checking only the root leaves the child
unexamined -- which is how a target can be reported cleanly shut down and
still come up with a dirty filesystem."
  (let ((port (open-input-file "/proc/mounts")))
    (let loop ((line (read-line port)) (acc '()))
      (cond ((eof-object? line)
             (close-port port)
             (reverse acc))
            (else
             (let* ((fields (string-tokenize line))
                    (point (second fields)))
               (loop (read-line port)
                     (if (or (string=? point root)
                             (string-prefix? (string-append root "/") point))
                         (cons (list point (first fields) (third fields))
                               acc)
                         acc))))))))

(define (finish-target root)
  "Unmount ROOT and settle its filesystem with the command its capability row
names.  Raise an installer error if the target stays mounted or the check
cannot repair the filesystem."
  (unless (member root '("/" "//"))
    (let ((mounts (target-mounts root)))
      (log-line "==> unmounting ~a" root)
      (system* "sh" "-c" (string-append "umount -R " root " 2>/dev/null || true"))
      ;; Every mount recorded under ROOT has to be gone, not just ROOT
      ;; itself: a child left behind keeps its filesystem dirty, and the
      ;; next boot reports a target that was not shut down cleanly.
      (for-each
       (lambda (mount)
         (let ((point (first mount)))
           (when (zero? (status:exit-val (system* "mountpoint" "-q" point)))
             (error "the target is still mounted; it cannot be shut down cleanly"
                    point))))
       mounts)
      ;; Each device is settled by its own capability row; a file system
      ;; with no row is settled by the unmount alone.
      (for-each
       (lambda (mount)
         (let* ((device (second mount))
                (type (third mount))
                (row (fs-lookup type))
                (settle (and row (fs-capability-settle row))))
           (when (and settle (file-exists? device))
             (log-line "==> checking ~a" device)
             (let ((status (status:exit-val
                            (system* "sh" "-c"
                                     (string-append (string-join settle " ")
                                                    " " device
                                                    " >/dev/null 2>&1")))))
               ;; The checker exits with a bitmask: 1 means errors corrected,
               ;; 4 means errors left uncorrected — the latter must not be
               ;; reported as a successful install.
               (when (and status (>= status 4))
                 (error "the filesystem check could not repair the target"
                        device))))))
       mounts))))

(define (authorize-declared-keys answers)
  "Authorise the signing keys the answers name, when they are readable.  A
failure is reported, not fatal: an unauthorised builder simply will not be
used, and the installation falls back to the sources it can trust."
  (for-each
   (lambda (key)
     (cond ((not (file-exists? key))
            ;; The answers named a key the medium cannot see; say so rather
            ;; than leave the operator wondering why nothing was substituted.
            (log-line "no such signing key: ~a; its substitutes will be refused" key))
           ((zero? (run-command/stream
                    "sh" "-c"
                    (format #f "guix archive --authorize < ~a" key)))
            (call-with-values
                (lambda ()
                  (run-command "sh" "-c" "wc -l < /etc/guix/acl"))
              (lambda (status entries)
                (log-line "authorised ~a (acl: ~a entries)"
                          key (string-trim-both entries)))))
           (else
            (log-line "could not authorise ~a; its substitutes will be refused" key))))
   (selection-signing-keys answers)))

(define (apply-proxy-environment answers)
  "Put the proxy from the answers into this process's environment: channel
fetches and any HTTP the installer performs itself read these variables."
  (let ((environment (selection-proxy-environment answers)))
    (unless (null? environment)
      (for-each (lambda (pair) (setenv (car pair) (cdr pair)))
                environment)
      (log-line "proxy: http=~a https=~a no_proxy=~a"
                (or (assoc-ref environment "http_proxy") "-")
                (or (assoc-ref environment "https_proxy") "-")
                (or (assoc-ref environment "no_proxy") "-")))))

(define (wait-for-daemon-socket attempts)
  "Wait for the guix-daemon socket, up to ATTEMPTS seconds."
  (cond ((file-exists? "/var/guix/daemon-socket/socket") #t)
        ((zero? attempts) #f)
        (else (sleep 1) (wait-for-daemon-socket (- attempts 1)))))

;; What the detector looks at is parameterised so a test can answer for both
;; sides without a running shepherd: the herd program, by name on PATH or by
;; path, and the socket directory herd talks to.
(define %herd-program (make-parameter "herd"))
(define %shepherd-socket-dir (make-parameter "/run/shepherd"))

(define (program-on-path? program)
  "True when PROGRAM is found: on PATH by name, or as the file itself when
PROGRAM is already a path."
  (cond ((and (string? program) (string-prefix? "/" program))
         (file-exists? program))
        ((getenv "PATH")
         (any (lambda (directory)
                (file-exists? (string-append directory "/" program)))
              (string-split (getenv "PATH") #\:)))
        (else #f)))

(define (shepherd-available?)
  "True when a shepherd answers on this system: `herd' is on PATH and the
socket directory it talks to exists.  Anything else is a system where a
restart cannot be asked for, let alone answered."
  (and (program-on-path? (%herd-program))
       (file-exists? (%shepherd-socket-dir))))

(define (restart-guix-daemon answers)
  "Restart guix-daemon so that it inherits the proxy environment and the
declared substitute URLs.  Substitutes are fetched by the daemon, so
exporting the variables in this process does not reach them.  The restart is
part of every install; GRADUS_NO_DAEMON_RESTART=1 leaves a daemon the
operator does not own alone."
  (when (not (getenv "GRADUS_NO_DAEMON_RESTART"))
    (if (shepherd-available?)
        (begin
          (log-line "restarting guix-daemon to apply the proxy")
          (unless (zero? (run-command/stream "herd" "stop" "guix-daemon"))
            (log-line "could not stop guix-daemon")
            (exit +exit-install+))
          ;; A rerun must not leave a previous daemon competing for the store
          ;; locks; the restart owns the daemon from here on.
          (run-command/stream "pkill" "-x" "guix-daemon")
          (sleep 1)
          (let* ((urls (selection-substitute-urls answers))
                 (url-option (if (pair? urls)
                                 (string-append " --substitute-urls='"
                                                (string-join urls " ") "'")
                                 "")))
            (unless (zero? (run-command/stream
                            "sh" "-c"
                            (string-append
                             "guix-daemon --build-users-group=guixbuild"
                             url-option
                             " >/var/log/gradus-daemon.log 2>&1 &")))
              (log-line "could not start guix-daemon")
              (exit +exit-install+)))
          (unless (wait-for-daemon-socket 20)
            (log-line "the daemon socket did not appear; restore it with 'herd start guix-daemon'")
            (exit +exit-install+)))
        ;; Without a shepherd there is nothing to ask: the restart is skipped
        ;; rather than aborting the install it is only a part of (#112).  The
        ;; honest cost is the one line below, so an operator who needs the new
        ;; proxy applied knows what to do.
        (log-line "no shepherd found (no herd on PATH, no /run/shepherd); skipping the guix-daemon restart -- the daemon keeps its current substitute URLs, and an operator who needs the new proxy applied must restart the daemon themselves (or set GRADUS_NO_DAEMON_RESTART=1 knowingly)"))))


;;; The three things the answers may ask for that are not part of the
;;; declaration: a script to run before the target is written, files to place
;;; in it afterwards, and a script to run inside it.  All three are named by
;;; the answers, all three are shown before they run, and none of them runs
;;; under `--dry-run'.

(define (url? source)
  (and (string? source) (string-match "^https?://" source)))

(define (copy-source! source port)
  "Write SOURCE to PORT.  A URL is fetched, an existing file is copied, and
anything else is the literal content of the file — in that order, so that a
certificate handed over as text does not have to be quoted as a path."
  (cond ((url? source)
         (let* ((response (http-get source #:streaming? #t))
                (head (if (pair? response) (car response) response))
                (body (if (pair? response) (cdr response) (response-port head))))
           (unless (= 200 (response-code head))
             (error (format #f "cannot fetch ~a: HTTP ~a"
                            source (response-code head))))
           (let loop ()
             (let ((char (read-char body)))
               (unless (eof-object? char)
                 (write-char char port)
                 (loop))))))
        ((file-exists? source)
         (call-with-input-file source
           (lambda (in)
             (let loop ()
               (let ((char (read-char in)))
                 (unless (eof-object? char)
                   (write-char char port)
                   (loop)))))))
        ((and (string? source) (string-prefix? "/" source))
         (error "no such file for" source))
        (else
         (display source port))))

(define (run-script! label path)
  "Run PATH with sh and log it as LABEL.  A script that fails stops the
installation, because the failure belongs to the script and not to the
installer, and the report names the script."
  (log-line "~a: ~a" label path)
  (unless (and (string? path) (file-exists? path))
    (error (format #f "~a script does not exist" label) path))
  (unless (zero? (run-command/stream "/bin/sh" path))
    (log-line "~a failed; the installation stops here" label)
    (exit +exit-install+)))

(define (run-pre-install! answers)
  "Run the pre-install script in the live environment, before anything is
written to a disk.  Running it later would mean the target had already been
partitioned by a script the operator has not seen fail."
  (let ((scripts (assq-ref answers 'scripts)))
    (when scripts
      (let ((path (assq-ref scripts 'pre-install)))
        (when path (run-script! "pre-install" path))))))

(define (install-target-files! answers root)
  "Write the files the answers name into ROOT.  Each destination is under
ROOT because the answers are validated for an absolute path, and each keeps
the owner and mode it asked for."
  (for-each
   (lambda (entry)
     (let* ((destination (assq-ref entry 'destination))
            (path (string-append root destination))
            (owner (assq-ref entry 'owner))
            (mode (assq-ref entry 'mode)))
       (log-line "file: ~a" destination)
       (unless (zero? (run-command/stream "mkdir" "-p" (dirname path)))
         (error "cannot create the directory for" destination))
       (call-with-output-file path
         (lambda (port) (copy-source! (assq-ref entry 'source) port)))
       (when owner
         (unless (zero? (run-command/stream "chown" owner path))
           (error "cannot set the owner of" destination)))
       (when mode
         (unless (zero? (run-command/stream "chmod" mode path))
           (error "cannot set the mode of" destination)))))
   (or (assq-ref answers 'files) '())))

(define (store-shell root)
  "A shell found in ROOT's own store, or #f.  The store is searched by name
rather than by path because the two closures need not agree on which bash
they carry, and an install that has already written a declaration should not
fail for want of knowing the host's path."
  (let* ((store (string-append root "/gnu/store"))
         (dir (and (file-exists? store) (opendir store))))
    (if (not dir)
        #f
      (let loop ((name (readdir dir)) (found #f))
        (cond (found (closedir dir) found)
              ((eof-object? name) (closedir dir) #f)
              (else
               (loop (readdir dir)
                     (or found
                         (and (string-contains name "bash")
                              (let ((sh (string-append store "/" name "/bin/sh")))
                                (and (file-exists? sh)
                                     (string-append "/gnu/store/" name "/bin/sh"))))))))))))

(define (target-shell root)
  "The shell to run a script with inside ROOT.

A Guix system has no /bin/sh of its own: every executable lives in the store.
The host's own resolved path is the common answer -- both sides usually carry
the same closure -- but not the only one, so the target's store is searched
when it is not there.  A target with no shell at all is refused rather than
run with a shell found somewhere else."
  (let* ((host (catch #t
                 (lambda () (canonicalize-path "/bin/sh"))
                 (lambda args #f)))
         (inside (and host (string-append root host))))
    (cond ((and host inside (file-exists? inside)) host)
          ((file-exists? (string-append root "/bin/sh")) "/bin/sh")
          ((store-shell root))
          (else (error "no shell inside the target; refusing to run the post-install script"
                       root)))))

(define (run-post-install! answers root)
  "Run the post-install script inside ROOT.  The script is copied in, run
from inside the target so that it sees the system it belongs to, and removed
afterwards: an installer leaves a declaration behind, not its own debris."
  (let ((scripts (assq-ref answers 'scripts)))
    (when scripts
      (let ((path (assq-ref scripts 'post-install)))
        (when path
          (let ((inside (string-append root "/tmp/gradus-post-install.sh")))
            (unless (and (string? path) (file-exists? path))
              (error "post-install script does not exist" path))
            (log-line "post-install: ~a" path)
            (unless (zero? (run-command/stream "cp" path inside))
              (error "cannot copy the post-install script into the target"
                     path))
            (let ((status (run-command/stream "chroot" root
                                              (target-shell root)
                                              "/tmp/gradus-post-install.sh")))
              (system* "rm" "-f" inside)
              (unless (zero? status)
                (log-line "the post-install script failed with status ~a"
                          status)
                (exit +exit-install+)))))))))


;;; Trust.  An extra certificate authority has to reach two things: the
;;; installation itself, and the installed system afterwards.  The mechanism is
;;; the one Guix's own services already point at -- a PEM bundle at
;;; /etc/ssl/certs/ca-certificates.crt -- built by concatenation, so the
;;; installer gains no dependency to do it.  Hashing the directory the way
;;; nss-certs does would need openssl at run time, and nss-certs uses it only
;;; at build time.

(define %system-certificate-directories
  '("/etc/ssl/certs" "/etc/pki/tls/certs" "/usr/share/ca-certificates"))

(define (read-all path)
  "The contents of PATH, or #f when it cannot be read."
  (catch #t
    (lambda ()
      (call-with-input-file path
        (lambda (port)
          (let loop ((chars '()))
            (let ((char (read-char port)))
              (if (eof-object? char)
                  (list->string (reverse chars))
                  (loop (cons char chars))))))))
    (lambda _ #f)))

(define (pem-in? contents)
  "Whether CONTENTS holds a certificate rather than a hash table entry."
  (and contents (string-contains contents "-----BEGIN CERTIFICATE")))

(define (system-certificates)
  "Every certificate this host already trusts, concatenated.  The hashed names
in these directories are symlinks to the PEM files, so both are read; a
missing directory costs nothing, and a duplicate costs nothing either."
  (string-join
   (filter-map
    (lambda (directory)
      (let ((files (catch #t
                     (lambda () (scandir directory))
                     (lambda _ #f))))
        (and files
             (let ((pems (filter (lambda (name)
                                   (or (string-suffix? ".pem" name)
                                       (string-suffix? ".0" name)))
                                 files)))
               (and (pair? pems)
                    (string-join
                     (filter-map
                      (lambda (name)
                        (let ((contents (read-all
                                         (string-append directory "/" name))))
                          (and (pem-in? contents) contents)))
                      pems)
                     "\n"))))))
    %system-certificate-directories)
   "\n"))

(define (build-ca-bundle answers destination)
  "Write the certificates of ANSWERS after the ones this host already trusts,
and return DESTINATION, or #f when the answers name none.  A source that is
not a certificate is refused here, before anything is fetched with it."
  (let ((extra (and (assq-ref answers 'source)
                    (assq-ref (assq-ref answers 'source) 'tls-certificates))))
    ;; `if' rather than `when': an unanswered question has to say no, and
    ;; `when' returns an unspecified value that is truthy.
    (if (not (pair? extra))
        #f
      (let ((theirs (map (lambda (source)
                           (let ((contents (and (file-exists? source)
                                                (read-all source))))
                             (or (and (pem-in? contents) contents)
                                 (answers-error
                                  (format #f "not a certificate: ~a" source)))))
                         extra)))
        (call-with-output-file destination
          (lambda (port)
            (display (system-certificates) port)
            (newline port)
            (for-each (lambda (pem) (display pem port) (newline port))
                      theirs)))
        destination))))

(define (trust-certificates! answers)
  "Make the certificates of ANSWERS part of this installation's trust, and
return the bundle's path, or #f when the answers name none.  The three
variables are the ones git, curl and the Guix daemon read; the live
environment keeps them until the installation ends."
  (let ((bundle (build-ca-bundle
                 answers
                 (string-append (or (getenv "TMPDIR") "/tmp")
                                "/gradus-ca-certificates.crt"))))
    (when bundle
      (log-line "trusting ~a" bundle)
      (setenv "SSL_CERT_FILE" bundle)
      (setenv "GIT_SSL_CAINFO" bundle)
      (setenv "CURL_CA_BUNDLE" bundle))
    bundle))


(define (nm-keyfile-value value)
  "A value written into a keyfile.  NetworkManager's keyfile format is
key=value lines, so a value that carried a newline would inject a setting of
the operator's choosing — a passphrase or SSID with a newline in it is not a
passphrase, it is a configuration edit.  Return the value unchanged when it is
safe, and signal an error otherwise rather than writing a broken file."
  (let ((text (if (string? value) value (format #f "~a" value))))
    (when (or (string-contains text "\n")
              (string-contains text "\r"))
      (error "a network value contains a newline, which a keyfile cannot hold:"
             (string-length text) "characters"))
    text))

(define (emit-nm-wireless network security)
  "The [wifi] and [wifi-security] sections a wireless keyfile needs, or the
empty string for a wired connection.  A keyfile without `key-mgmt' would
inherit NetworkManager's default of `none' and treat a protected network as
open, so every security type states it."
  (if (not (memq security '(wpa-psk wpa-eap)))
      ""
      (let ((ssid (assq-ref network 'ssid))
            (passphrase (assq-ref network 'passphrase)))
        (string-append
         "\n" "[wifi]" "\n"
         "mode=infrastructure" "\n"
         (format #f "ssid=~a" (nm-keyfile-value ssid)) "\n"
         "\n" "[wifi-security]" "\n"
         (if (eq? security 'wpa-psk)
             (string-append "key-mgmt=wpa-psk" "\n"
                            (format #f "psk=~a"
                                    (nm-keyfile-value passphrase)) "\n")
             ;; EAP is a key-management type of its own: without this line
             ;; NetworkManager would read the profile as an open network.
             "key-mgmt=wpa-eap\n")))))

(define (emit-nm-eap eap)
  "The [802-1x] section of an EAP keyfile.  `password' is the secret the
answer carried; certificate paths are references NetworkManager reads on the
target, never copies."
  (let ((method (assq-ref eap 'eap-method))
        (inner (assq-ref eap 'eap-inner))
        (identity (assq-ref eap 'identity))
        (anonymous (assq-ref eap 'anonymous-identity))
        (password (assq-ref eap 'password))
        (client-cert (assq-ref eap 'client-certificate))
        (ca (assq-ref eap 'ca-certificate)))
    (string-append
     "[802-1x]" "\n"
     (format #f "eap=~a" (string-downcase (symbol->string method))) "\n"
     (format #f "identity=~a" (nm-keyfile-value identity)) "\n"
     (if anonymous
         (string-append (format #f "anonymous-identity=~a"
                                (nm-keyfile-value anonymous)) "\n")
         "")
     ;; An empty CA means the server is not verified; the page said so, and
     ;; the key stays present rather than falling back to a system default
     ;; the operator did not choose.
     (format #f "ca-cert=~a" (if (non-empty-string? ca) ca "")) "\n"
     (if client-cert
         (string-append (format #f "client-cert=~a" client-cert) "\n")
         "")
     ;; `eap-method' is spelled in capitals in the contract (PEAP, TTLS, TLS,
     ;; PWD); a value written in another case is the same method, so compare
     ;; without regard to case rather than silently omitting phase2-auth.
     (if (memq (string->symbol (string-upcase (symbol->string method)))
               '(PEAP TTLS))
         (string-append (format #f "phase2-auth=~a"
                                (string-downcase (symbol->string inner))) "\n")
         "")
     (if password
         (string-append (format #f "password=~a"
                                (nm-keyfile-value password)) "\n")
         ""))))

(define (nm-keyfile-name answers)
  "The file name the keyfile is written under.  One connection is persisted, so
one name; the static case keeps the name released installs already wrote."
  (if (eq? (assq-ref (assq-ref answers 'network) 'management) 'static)
      "gradus-static"
      "gradus-network"))

(define (nm-keyfile-uuid answers)
  "A UUID for the persisted connection, derived from its name.

NetworkManager refuses a keyfile with no `connection.uuid' (`uuid: property
is missing').  A name-derived value rather than a random one keeps a reinstall
replacing the same connection instead of adding a second copy, and keeps the
output of this function a pure function of its input."
  (let ((name (nm-keyfile-name answers)))
    (let* ((fnv (lambda (seed)
                  (let loop ((i 0) (h seed))
                    (if (>= i (string-length name))
                        h
                        (loop (+ i 1)
                              (modulo (* (logxor h (char->integer
                                                     (string-ref name i)))
                                         16777619)
                                      4294967296))))))
           ;; Four independent FNV-1a passes give 128 bits without a
           ;; crypto dependency; the version nibble is 4 and the variant
           ;; nibble 8, so NetworkManager's uuid validation accepts it.
           (w (map fnv '(2166136261 3735928559 305419896 2779096485)))
           (a (list-ref w 0)) (b (list-ref w 1))
           (c (list-ref w 2)) (d (list-ref w 3)))
      (format #f "~8,'0x-~4,'0x-4~3,'0x-8~3,'0x-~12,'0x"
              a (modulo b 65536) (modulo b 4096) (modulo c 4096)
              (modulo (logior (ash c 16) d) 281474976710656)))))

(define (nm-keyfile answers)
  "The NetworkManager keyfile the answers ask for, or #f.

Two cases produce one.  A desktop on a static address needs it because
NetworkManager, not `static-networking', is what brings that interface up.  A
desktop whose answers explicitly persist a wireless connection needs it so
the target reconnects without asking for the secret again.

The passphrase is a secret: it is written into a file NetworkManager keeps
root-owned and mode 0600, and never into the declaration, which is what
`serialize.scm' would put in the store."
  (let* ((network (assq-ref answers 'network))
         (security (and network (assq-ref network 'security)))
         (persist (and network (assq-ref network 'persist-credentials)))
         (static? (and network (eq? (assq-ref network 'management) 'static)))
         (persisted? (and persist (memq security '(wpa-psk wpa-eap)))))
    (and (desktop-environment? answers)
         network
         (or static? persisted?)
         (let* ((interface (or (assq-ref network 'interface) "eth0"))
                (kind (or (assq-ref network 'kind) 'ethernet))
                (wireless? (or persisted? (eq? kind 'wireless)))
                (servers (or (assq-ref network 'name-servers) '()))
                (address (assq-ref network 'address))
                (gateway (assq-ref network 'gateway)))
           (string-append
            "[connection]" "\n"
            (format #f "id=~a" (nm-keyfile-name answers)) "\n"
            (format #f "uuid=~a" (nm-keyfile-uuid answers)) "\n"
            (format #f "type=~a" (if wireless? "wifi" "ethernet")) "\n"
            (format #f "interface-name=~a" interface) "\n"
            "autoconnect=true" "\n"
            "\n"
            (if wireless? "" "[ethernet]\n")
            (emit-nm-wireless network security)
            (if (eq? security 'wpa-eap)
                (string-append (emit-nm-eap (assq-ref network 'eap)) "\n")
                "")
            "[ipv4]" "\n"
            (if static?
                (string-append
                 "method=manual" "\n"
                 (format #f "address1=~a,~a" address gateway) "\n")
                "method=auto\n")
            (if (null? servers) "" (format #f "dns=~{~a;~}" servers))
            (if (null? servers) "" "\n")
            "may-fail=false" "\n"
            "\n" "[ipv6]" "\n"
            "method=disabled" "\n")))))

(define (wpa-supplicant-conf answers)
  "The wpa_supplicant configuration the live session needs to join the network
the answers name, or #f when they name none.

This file carries the passphrase or the EAP password.  It is handed to
`wpa_supplicant` as a path, never as an argument, and the caller writes it
through `with-secret-file`, which keeps it in memory and removes it
afterwards."
  (let* ((network (assq-ref answers 'network))
         (security (and network (assq-ref network 'security)))
         (ssid (and network (assq-ref network 'ssid))))
    (and network
         (memq security '(wpa-psk wpa-eap))
         (non-empty-string? ssid)
         (let ((eap (assq-ref network 'eap)))
           (string-append
            "ctrl_interface=/var/run/wpa_supplicant" "\n"
            "network={" "\n"
            (format #f "    ssid=\"~a\"" ssid) "\n"
            (cond
             ((eq? security 'wpa-psk)
              (string-append
               "    key_mgmt=WPA-PSK" "\n"
               (format #f "    psk=\"~a\"" (assq-ref network 'passphrase)) "\n"))
             (else
              (let ((method (assq-ref eap 'eap-method))
                    (inner (assq-ref eap 'eap-inner))
                    (identity (assq-ref eap 'identity))
                    (anonymous (assq-ref eap 'anonymous-identity))
                    (password (assq-ref eap 'password))
                    (client-cert (assq-ref eap 'client-certificate))
                    (ca (assq-ref eap 'ca-certificate)))
                (string-append
                 "    key_mgmt=WPA-EAP" "\n"
                 (format #f "    eap=~a" (string-upcase (symbol->string method))) "\n"
                 (if (memq (string->symbol (string-upcase (symbol->string method)))
                           '(PEAP TTLS))
                     (format #f "    phase2=\"auth=~a\"\n"
                             (string-upcase (symbol->string inner)))
                     "")
                 (format #f "    identity=\"~a\"" identity) "\n"
                 (if anonymous
                     (format #f "    anonymous_identity=\"~a\"" anonymous) "")
                 (if anonymous "\n" "")
                 (if password
                     (format #f "    password=\"~a\"" password) "")
                 (if password "\n" "")
                 (if client-cert
                     (format #f "    client_cert=\"~a\"" client-cert) "")
                 (if client-cert "\n" "")
                 ;; No CA means the server is not verified; the page said so.
                 (if (non-empty-string? ca)
                     (format #f "    ca_cert=\"~a\"" ca)
                     "    # ca_cert omitted: the server is not verified")
                 "\n"))))
            "}" "\n")))))

(define (live-join-command answers conf-path)
  "The argument list that joins the wireless network in ANSWERS, given the path
of the configuration file holding its secret.

A separate, pure function because the property that matters — no secret in
any argument — is only testable if the real list can be inspected.  A
passphrase passed as an argument is visible to every user in `ps' on the live
medium."
  (let ((interface (or (assq-ref (assq-ref answers 'network) 'interface)
                       "wlan0")))
    (list (system-tool "wpa_supplicant") "-B" "-i" interface "-c" conf-path)))

(define (connect-live-network! answers)
  "Join the wireless network the answers name, so the install can reach its
substitutes.  A no-op when the answers name no secured wireless connection.

The secret reaches `wpa_supplicant' through a 0600 file under /dev/shm and is
deleted when this returns; it is never an argument, so it never appears in
`ps', and never a log line."
  (let ((conf (wpa-supplicant-conf answers)))
    (when conf
      (let ((interface (or (assq-ref (assq-ref answers 'network) 'interface)
                           "wlan0")))
        (log-line "joining the wireless network on ~a" interface)
        (with-secret-file
         conf
         (lambda (path)
           (unless (zero? (apply run-command/stream
                                 (live-join-command answers path)))
             (error "cannot join the wireless network on" interface))))
        ;; The supplicant associates; an address still has to be asked for.
        (unless (zero? (run-command/stream (system-tool "dhcpcd") interface))
          (log-line "no lease arrived on ~a; the network page can still be used"
                    interface))
        (log-line "wireless network joined on ~a" interface)))))

(define (install-network-keyfile! answers root)
  "Write the keyfile the answers ask for into ROOT, with the mode
NetworkManager insists on -- root-owned and readable by no one else, or it is
ignored.  Nothing is written when the answers do not ask for one."
  (let ((content (nm-keyfile answers)))
    (when content
      (let ((path (string-append root
                                 "/etc/NetworkManager/system-connections/"
                                 (nm-keyfile-name answers)
                                 ".nmconnection")))
        (log-line "network credentials: NetworkManager keyfile for the target")
        (unless (zero? (run-command/stream "mkdir" "-p" (dirname path)))
          (error "cannot create the NetworkManager directory" path))
        ;; The file must not exist before its mode is set: a `call-with-output-file'
        ;; creates it 0666-and-umask, and a window where a secret is readable by
        ;; another user is exactly what this file exists to avoid.
        (let ((port (open-file path "w")))
          (chmod path #o600)
          (display content port)
          (close-port port))
        (unless (zero? (run-command/stream "chmod" "600" path))
          (error "cannot set the mode of the NetworkManager keyfile" path))
        path))))

(define (prepare-answers/alist answers answers-file root)
  "Validate ANSWERS, prepare and mount the target beneath ROOT and write the
declaration it renders.  ANSWERS-FILE is where the answers are recorded for
provenance.  Return two values: the declaration path and the device map the
prepare step read back, which a later re-render needs."
  (prepare-validated-target (validate-answers answers) root))

(define (prepare-validated-target answers root)
  "Prepare ROOT from the validated selection without reopening its manifest."
  (log-line "==> [1/4] preparing the target beneath ~a" root)
  (when (eq? (assq-ref (assq-ref answers 'boot) 'bootloader) 'none)
    (log-line "warning: no bootloader will be installed; the machine will not boot unaided"))
  (trust-certificates! answers)
  (let* ((device-map (prepare-target answers))
         (os (render-answers/devices answers device-map))
         (declaration "/tmp/gradus-declaration.scm"))
    (apply-proxy-environment answers)
    ;; The keys are authorised before the daemon is restarted, not after: the
    ;; daemon reads the ACL when it starts, so a restart that precedes the
    ;; authorisation leaves it refusing every substitute the new builder signs
    ;; -- and the installation quietly builds everything from source.
    (authorize-declared-keys answers)
    (restart-guix-daemon answers)
    (serialize-to-file declaration answers device-map)
    (log-line "==> [2/4] mounting the target beneath ~a" root)
    (catch #t
      (lambda () (mount-plan (configuration-plan os) root))
      (lambda (key . args)
        (log-line "cannot prepare the target: ~a" args)
        (exit +exit-target+)))
    (values declaration device-map)))

(define (keep-channels-file! source root answers)
  "Keep the channel file the install used — SOURCE, a scratch copy — beside
the other artefacts at /etc/gradus/channels.scm, and copy it to every place a
caller on the target reads channels from: root's and each user's
~/.config/guix/channels.scm (#110).  `guix pull -C' and `guix system
reconfigure' read the *caller's* channels file, which /etc/gradus is not.  A
file that is already there is an operator's own and is left alone."
  (let ((kept (string-append root "/etc/gradus/channels.scm")))
    (mkdir-p (dirname kept))
    (copy-file source kept)
    (log-line "channels file kept at ~a" kept)
    (for-each
     (lambda (home)
       (let ((user (car home))
             (target (string-append root (cdr home)
                                    "/.config/guix/channels.scm")))
         (if (file-exists? target)
             (log-line "channels file already at ~a; left alone" target)
             (begin
               (mkdir-p (dirname target))
               (copy-file kept target)
               ;; The installing process runs as root, so a user's copy is
               ;; chowned to that user when the account is resolvable here;
               ;; on the live medium it may not be yet.  A chown the process
               ;; cannot do (running unprivileged, say) leaves the copy as
               ;; root made it, and says so.
               (let ((entry (false-if-exception (getpwnam user))))
                 (when (and entry
                            (not (false-if-exception
                                  (chown target
                                         (passwd:uid entry)
                                         (passwd:gid entry)))))
                   (log-line "cannot chown the channels copy at ~a to ~a; left as it was written"
                             target user)))
               (log-line "channels file kept at ~a" target)))))
     (cons (cons "root" "/root")
           (map (lambda (user)
                  (let ((name (assq-ref user 'name)))
                    (cons name (string-append "/home/" name))))
                (or (assq-ref answers 'users) '()))))
    (delete-file source)))

(define (init-options answers)
  "The command-line options `guix system init' is given for ANSWERS.  Two
things the answers decide cannot be expressed in the declaration alone:

- the substitute URLs, which are a command-line setting;
- `--no-bootloader' when the bootloader is `none': the declaration says
  `(bootloader #f)' and init would otherwise install a bootloader anyway,
  which is exactly what the operator asked it not to do."
  (let ((urls (selection-substitute-urls answers)))
    (append (if (null? urls) '()
                (list (string-append "--substitute-urls="
                                     (string-join urls " "))))
            (if (eq? (assq-ref (assq-ref answers 'boot) 'bootloader) 'none)
                (list "--no-bootloader")
                '()))))

(define (install-declaration! answers answers-file root declaration)
  "Install DECLARATION beneath ROOT with 'guix system init' and record the
result.  The declaration is built before the target is written, so a
declaration that does not build stops the install before it reaches the
system."
  (log-line "==> [3/4] installing the system (downloads may take 10-30 minutes)")
  ;; Channels are applied to the live environment before the system is
  ;; installed, because `guix system init' takes no channel file: a package the
  ;; declaration asks for can only come from a channel that is already there.
  ;;
  ;; The file is written outside the target and copied in afterwards.  The
  ;; target has to be empty when `guix system init' runs — anything in it is
  ;; cleared first — so a file written there beforehand would either be
  ;; destroyed or stop the install.
  (let* ((source (and (pair? answers) (assq-ref answers 'source)))
         (declared (and source (assq-ref source 'channels)))
         (scratch (and (pair? declared)
                       (string-append (or (getenv "TMPDIR") "/tmp")
                                      "/gradus-channels.scm")))
         (resolved (and scratch
                        (begin (pull-channels! declared scratch log-line)
                               (resolved-channels declared)))))
    (let* ((urls (selection-substitute-urls answers))
           (options (init-options answers))
           (no-bootloader? (and (memq "--no-bootloader" options) #t)))
      (when (pair? urls)
        (log-line "substitutes: ~a" (string-join urls " ")))
      (when no-bootloader?
        (log-line "no bootloader will be installed; the machine keeps the one it has"))
      (unless (zero? (apply run-command/stream
                            (append (list "guix" "system" "init")
                                    options
                                    (list declaration root))))
        (exit +exit-install+)))
    (write-provenance root declaration "answers"
                      (and resolved (cons 'channels resolved)))
    ;; Keep the channel file the install actually used, beside the other
    ;; artefacts: it is the input to `guix pull -C' on the target, and the
    ;; contract says the installer leaves it alone after writing it.
    (when scratch
      (keep-channels-file! scratch root answers)))
  ;; The bundle goes where the installer already owns /etc/gradus, so it never
  ;; collides with whatever the system profile puts in /etc/ssl.
  (let ((bundle (build-ca-bundle
                 answers (string-append root "/etc/gradus/ca-certificates.crt"))))
    (when bundle
      (log-line "certificate bundle kept at ~a/etc/gradus/ca-certificates.crt"
                root)))
  (install-target-files! answers root)
  ;; A desktop's static address lives nowhere in the declaration: the
  ;; keyfile is what carries it, and the target has to still be mounted for
  ;; the file to be written where NetworkManager reads it.  The call no-ops
  ;; when the answers ask for nothing.
  (install-network-keyfile! answers root)
  (run-post-install! answers root)
  (finish-target root)
  (log-line "==> [4/4] installed; declaration kept at ~a/etc/config.scm" root))

(define (install-answers/alist answers answers-file root)
  "Prepare the target from the ANSWERS alist, render, mount and install.
ANSWERS-FILE is where the answers are (or will be) recorded for provenance."
  ;; Check the original keys before folding the manifest into extra packages.
  (let ((answers (validate-answers answers)))
    (run-pre-install! answers)
    ;; The install needs the network for its substitutes.  Joining it here,
    ;; after validation and after the operator's own hook, means a bad answer
    ;; file never touches an interface and a good one reaches the network the
    ;; answers named.  A no-op for a wired or unsecured connection: the live
    ;; medium's dhcpcd already covers those.
    (connect-live-network! answers)
    (call-with-values
        (lambda () (prepare-validated-target answers root))
      (lambda (declaration device-map)
        (install-declaration! answers answers-file root declaration)))))

(define (install-answers answers-file root)
  "Read ANSWERS-FILE and install the system it describes beneath ROOT."
  (install-answers/alist (read-answers answers-file) answers-file root))