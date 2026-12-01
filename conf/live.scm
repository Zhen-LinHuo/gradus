;; The live medium: a Guix System that boots straight into the installer.
;;
;; Build (from the repository root):
;;
;;   make iso                          # interactive medium
;;   GRADUS_ANSWERS=path make iso      # medium with the answers baked in
;;
;; Every console auto-logs in as root (mingetty on tty1–tty6, agetty on the
;; serial console) and runs /root/.bash_profile, which picks an entry point:
;;
;; - if a 9p share tagged `repo' carries answers.scm, or the medium was
;;   built with GRADUS_ANSWERS (both are read, 9p first), and the login
;;   happened on the serial console, the installer runs unattended;
;; - otherwise the wizard starts on the console the operator is looking at.
;;
;; Diagnostics go to /dev/console (the kernel console, ttyS0 here) so they
;; are captured by the serial log whatever console the login happened on.

(use-modules (gnu)
             (gnu services)
             (srfi srfi-1)
             (gnu services base)
             (gnu services networking)
             (gnu packages)
             (gnu packages linux))

;; Answers baked into the medium at build time; absent for the interactive one.
(define %baked-answers
  (let ((path (getenv "GRADUS_ANSWERS")))
    (if path
        (list (extra-special-file "/etc/answers.scm" (local-file path)))
        '())))

(define %live-profile
  (plain-file "live-profile"
              "#!/bin/sh
export TERM=linux
export GUILE_LOAD_PATH=/run/current-system/profile/share/guile/site/3.0${GUILE_LOAD_PATH:+:$GUILE_LOAD_PATH}
CONS=$(tty 2>/dev/null || echo unknown)
echo gradus-login-on-$CONS >/dev/console
D=/tmp/gradus-src-$(echo $CONS | tr -c a-zA-Z0-9 _)
mkdir -p $D && tar xzf /etc/gradus-src.tar.gz -C $D
cd $D
export GRADUS_WEB_ROOT=$D/gradus/web
export GRADUS_WEB_ADDRESS=0.0.0.0
echo gradus-diag-begin >/dev/console
df -h / /var /var/log 2>&1 | sed 's/^/diag: /' >/dev/console
mount | grep -E ' / | /var|overlay|tmpfs' | sed 's/^/diag: /' >/dev/console
ls -ld /var/log /var/log/guix 2>&1 | sed 's/^/diag: /' >/dev/console
echo gradus-diag-end >/dev/console
# The medium's /var/log comes off the read-only lower layer (mode 555), so
# the daemon cannot create its log directory there and every build dies at
mount -t tmpfs -o size=128m tmpfs /var/log 2>/dev/null || true
mkdir -p /var/log/guix
A=
mkdir -p /repo
# The virtio-9p device can appear after the consoles log in: early attempts
# report no channels available for device repo.  Retry rather than racing
# it, or a good share silently falls back to the baked answers.
i=0
while [ $i -lt 10 ] && ! mount -t 9p -o trans=virtio,ro repo /repo >/tmp/gradus-9p.out 2>&1; do
  i=$((i+1))
  sleep 1
done
if test -f /repo/answers.scm; then
  A=/repo/answers.scm
  echo gradus-answers-from-9p >/dev/console
elif test -f /etc/answers.scm; then
  A=/etc/answers.scm
  echo gradus-answers-baked >/dev/console
else
  echo gradus-no-answers-found >/dev/console
fi
if test -n \"$A\" && test \"$CONS\" = /dev/ttyS0; then
  guile -L . -s gradus/script.scm --answers $A --root /mnt/target
else
  test -n \"$A\" && echo gradus-answers-ignored-not-serial >/dev/console

  # No other option: the interactive mode tries the web front end first and
  # falls back to the console on its own (webui.md, Which front end).
  guile -L . -s gradus/script.scm
fi
echo gradus-installer-exit-$? >/dev/console
sleep 15
"))

(operating-system
  (host-name "gradus-live")
  (timezone "UTC")
  (locale "en_US.utf8")
  ;; The live medium boots from the CD (sr0) with its root in an overlayfs on
  ;; tmpfs: there is no real disk to install a bootloader onto.  Declaring a
  ;; target is what made Guix mount the first virtio disk (/dev/vda) as if it
  ;; were the system — which the installer then refused to write to, because it
  ;; was right.  An ISO image carries its own boot apparatus; the field stays
  ;; because the operating-system form requires it, with no target.
  (bootloader (bootloader-configuration
               (bootloader grub-bootloader)
               (terminal-outputs '(console serial))
               (serial-unit 0)
               (serial-speed 115200)))
  (file-systems %base-file-systems)
  (kernel-arguments '("console=ttyS0" "quiet"))
  (packages (append (map specification->package
                         '("parted" "cryptsetup" "dosfstools" "e2fsprogs"
                           "util-linux" "tmux" "guile" "guile-ncurses"
                           "gnutls"
                           "btrfs-progs" "xfsprogs" "nano"))
                    %base-packages))
  (services
   (append
    (list (extra-special-file "/etc/gradus-src.tar.gz"
                              (local-file "../.build/gradus-src.tar.gz"))
          (extra-special-file "/root/.bash_profile" %live-profile)
          (service dhcpcd-service-type))
    %baked-answers
    (modify-services %base-services
            ;; The guest otherwise uses Guix's default substitute hosts, which
            ;; are unreachable from this network (TLS handshake fails) — and
            ;; without substitutes it builds guix from source, which does not
            ;; fit the medium's 3.9G writable root.  Point it at the mirrors
            ;; this fleet already uses.
            (guix-service-type config =>
                               (guix-configuration
                                (inherit config)
                                (substitute-urls
                                 (list "https://cache01.wrt.astra-lab.org:10443/guix"
                                       "https://ds425plus.nb.internal/cache/guix/"
                                       "https://mirrors.sjtug.sjtu.edu.cn/guix"))))
            (mingetty-service-type config =>
                               (mingetty-configuration
                                (inherit config)
                                (auto-login "root")))
            (agetty-service-type config =>
                               (agetty-configuration
                                (inherit config)
                                (auto-login "root")))))))
