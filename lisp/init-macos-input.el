;;; init-macos-input.el --- Native macOS input method fixes -*- lexical-binding: t; -*-

;; ns-win.el stores the echo-area preedit length in ns-working-overlay.
;; The echo message can disappear before the IME commits its text.  Emacs
;; 31's ns-delete-working-text then calls substring on nil and aborts the
;; commit.  Discard only that stale echo-area state; preserve real overlays.
(defvar ns-working-overlay)

(defun my/ns-delete-stale-working-text (original &rest args)
  "Clear stale echo-area preedit state before calling ORIGINAL with ARGS."
  (when (and (integerp ns-working-overlay)
             (let ((message (current-message)))
               (or (null message)
                   (< (length message) ns-working-overlay))))
    (setq ns-working-overlay nil))
  (apply original args))

(with-eval-after-load 'ns-win
  (advice-add 'ns-delete-working-text :around
              #'my/ns-delete-stale-working-text))

(provide 'init-macos-input)
;;; init-macos-input.el ends here
