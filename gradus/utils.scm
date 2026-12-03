;;; gradus/utils.scm — process and logging helpers.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(define-module (gradus utils)
  #:use-module (ice-9 format)
  #:use-module (ice-9 popen)
  #:use-module (ice-9 rdelim)
  #:export (+exit-usage+
            +exit-validation+
            +exit-target+
            +exit-install+
            +exit-interrupted+
            log-line
            log-open
            log-close
            log-file
            run-command
            run-command/stream
            with-secret-file
            system-tool))

;;; Exit statuses, as documented in docs/contract.md §7.

(define +exit-usage+ 1)
(define +exit-validation+ 2)
(define +exit-target+ 3)
(define +exit-install+ 4)
(define +exit-interrupted+ 5)

(define (system-tool name)
  "Absolute path for NAME inside the running system's profile, falling back to
a bare name.  The installer's PATH does not include the profile's sbin, so sbin
tools (blkid, findfs) cannot be called by name."
  (let ((path (string-append "/run/current-system/profile/sbin/" name)))
    (if (file-exists? path) path name)))

(define %log-port #f)
(define %log-file #f)

(define (log-file)
  "The path the transcript is being written to, or #f when none is open.

A reader must ask for this rather than assume the path it asked for: when the
requested file cannot be written the transcript falls back to /tmp, and a
reader still watching the original path would report an empty log for an
install that is in fact being logged."
  %log-file)

(define (log-open file)
  "Append the transcript to FILE as well as standard error.  Append, not
overwrite: a second run must not erase the first run's record, and the web
page polls this same file while the install is in progress.

A transcript that cannot be written is a real failure, not a cosmetic one:
the web page reads this file to show progress, and an install whose log goes
nowhere is an install nobody can debug.  So a failure here falls back to a
path that is always writable, and says so on standard error rather than
silently degrading to stderr-only — which, under the web front end, reaches
nobody."
  (define (open-append path)
    ;; open-output-file has no append mode: open-file with O_APPEND is the
    ;; call that appends, and it is what a second run needs.
    (if (file-exists? path)
        (open-file path "a")
        (open-output-file path)))
  (define (remember port path)
    (set! %log-port port)
    (set! %log-file (and port path))
    port)
  (set! %log-port #f)
  (set! %log-file #f)
  (catch #t
    (lambda ()
      ;; Create the directory too: on the live medium /var/log may be a fresh
      ;; tmpfs, and on a normal system the directory exists.
      (let ((dir (dirname file)))
        (unless (file-exists? dir) (mkdir dir)))
      (remember (open-append file) file))
    (lambda (key . args)
      ;; /tmp is a tmpfs on the live medium and a normal directory elsewhere;
      ;; either way it is writable when /var/log is not.
      (let ((fallback "/tmp/gradus-install.log"))
        (format (current-error-port)
                "log-open: cannot write ~a (~a); falling back to ~a~%"
                file (apply format #f key args) fallback)
        (force-output (current-error-port))
        (remember (catch #t
                    (lambda () (open-append fallback))
                    (lambda _ #f))
                  fallback)))))

(define (log-close)
  "Close the transcript, if one is open.  Called when a run ends, so the last
lines are on disk before anyone reads the file."
  (when %log-port
    (catch #t
      (lambda () (force-output %log-port) (close-port %log-port))
      (lambda _ #f))
    (set! %log-port #f)))

(define* (log-line fmt #:rest args)
  "Write one line to the transcript and to standard error.  FMT and ARGS are
passed to `format'.

Both are flushed: the install runs in a thread, and an unflushed line reaches
nobody until the process exits — which, for a twenty-minute install, is
indistinguishable from a hang."
  (let ((line (apply format #f fmt args)))
    (format (current-error-port) "~a~%" line)
    (force-output (current-error-port))
    (when %log-port
      (format %log-port "~a~%" line)
      (force-output %log-port))))

(define (run-command program . args)
  "Run PROGRAM with ARGS, capturing standard output.  Return two values: the
exit status and the output as a string."
  (let* ((port (apply open-pipe* OPEN_READ program args))
         (output (let loop ((lines '()))
                   (let ((line (read-line port)))
                     (if (eof-object? line)
                         (apply string-append
                                (map (lambda (l) (string-append l "\n"))
                                     (reverse lines)))
                         (loop (cons line lines))))))
         (status (close-pipe port)))
    (values (status:exit-val status) output)))

(define (with-secret-file content thunk)
  "Call THUNK with the path of a 0600 temporary file holding CONTENT, removed
afterwards.  Used for key material that must not appear on a command line:
/dev/shm keeps it in memory, never on disk."
  (let ((path (string-append "/dev/shm/gradus-secret-"
                             (number->string (getpid)) "-"
                             (number->string (random 1000000)))))
    (let ((port (open-file path "w")))
      (chmod path #o600)
      (display content port)
      (close-port port))
    (dynamic-wind
      (lambda () #t)
      (lambda () (thunk path))
      (lambda () (when (file-exists? path) (delete-file path))))))

(define (run-command/stream program . args)
  "Run PROGRAM with ARGS, copying what it says to standard error and to the
transcript as it arrives.  Return the exit status.

Inherited output would go to the console, which under the web front end is
nobody's screen: a twenty-minute install would show its operator nothing but
the word `installing'.  Reading the pipe and writing each line through
log-line puts the command's own words in the transcript the page polls."
  ;; /bin/sh by absolute path: under a pure environment PATH may hold neither
  ;; sh nor the program, and the transcript is worth more than the search.
  (let* ((port (apply open-pipe* OPEN_READ
                      "/bin/sh" "-c" "exec \"$@\" 2>&1" "sh" program args))
         (status (let loop ()
                   (let ((line (read-line port)))
                     (if (eof-object? line)
                         (status:exit-val (close-pipe port))
                         (begin
                           (log-line "~a" line)
                           (loop)))))))
    (or status 1)))
