;;; ai-commit-ui-tests.el --- Tests of the three-layer Git Islands commit panel -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with: sh tests/run.sh tests/ai-commit-ui-tests.el
;; Exercises both GUI (SVG / pixel width) and TTY (text fallback / column width)
;; paths for the Commit message header, monospace body, footer mode line,
;; narrow collapsing, mouse click maps, keyboard shortcuts, history picker,
;; registered extra actions, standalone mode-line compatibility and islands
;; integration.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'seq)
(require 'git-islands-commit-panel)

(defun ai-commit-ui-test--find-span (string predicate)
  "Return the first index in STRING where PREDICATE holds for properties, or nil."
  (let ((len (length string))
        (pos 0)
        found)
    (while (and (< pos len) (not found))
      (when (funcall predicate pos (text-properties-at pos string))
        (setq found pos))
      (setq pos (or (next-property-change pos string) len)))
    found))

(defun ai-commit-ui-test--click (string pos area window)
  "Invoke the `down-mouse-1' binding at POS in STRING for AREA on WINDOW."
  (let* ((map (get-text-property pos 'local-map string))
         (down (and (keymapp map) (lookup-key map (vector area 'down-mouse-1))))
         (up (and (keymapp map) (lookup-key map (vector area 'mouse-1))))
         (event (list 'down-mouse-1 (list window area '(0 . 0) 0))))
    (should (functionp down))
    (should (eq up #'ignore))
    (funcall down event)))

(defun ai-commit-ui-test--color-values (color &optional _frame)
  "Parse hex COLOR as 16-bit RGB values for simulated GUI batch tests."
  (when (and (stringp color)
             (string-match "\\`#\\([0-9a-fA-F]\\{2\\}\\)\\([0-9a-fA-F]\\{2\\}\\)\\([0-9a-fA-F]\\{2\\}\\)\\'"
                           color))
    (list (* 257 (string-to-number (match-string 1 color) 16))
          (* 257 (string-to-number (match-string 2 color) 16))
          (* 257 (string-to-number (match-string 3 color) 16)))))

(defun ai-commit-ui-test--gui-width (string &optional _buffer)
  "Deterministic pixel-width estimator for GUI-path tests in batch Emacs."
  (let ((len (length string))
        (pos 0)
        (width 0))
    (while (< pos len)
      (let* ((next (or (next-property-change pos string) len))
             (disp (get-text-property pos 'display string)))
        (setq width
              (+ width
                 (cond
                  ((and (consp disp) (eq (car disp) 'image))
                   (let ((data (plist-get (cdr disp) :data)))
                     (if (and (stringp data)
                              (string-match "width=\"\\([0-9]+\\)\"" data))
                         (string-to-number (match-string 1 data))
                       16)))
                  ((and (consp disp) (eq (car disp) 'space))
                   (let ((w (plist-get (cdr disp) :width)))
                     (cond ((consp w) (car w))
                           ((numberp w) (* w 8))
                           (t 0))))
                  ((stringp disp)
                   (* 8 (length disp)))
                  (t
                   (* 8 (- next pos))))))
        (setq pos next)))
    width))

(defmacro ai-commit-ui-test--with-gui (body-width &rest body)
  "Run BODY with GUI display, SVG support and BODY-WIDTH pixels simulated."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
             ((symbol-function 'display-images-p) (lambda (&optional _) t))
             ((symbol-function 'image-type-available-p) (lambda (type) (eq type 'svg)))
             ((symbol-function 'expui-icons-svg-p) (lambda () t))
             ((symbol-function 'color-values) #'ai-commit-ui-test--color-values)
             ((symbol-function 'frame-char-height) (lambda (&optional _) 18))
             ((symbol-function 'window-body-width)
              (lambda (&optional _window pixelwise)
                (if pixelwise ,body-width (/ ,body-width 8))))
             ((symbol-function 'string-pixel-width) #'ai-commit-ui-test--gui-width))
     ,@body))

(defmacro ai-commit-ui-test--with-tty (columns &rest body)
  "Run BODY with TTY display (no SVG) and COLUMNS width simulated."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) nil))
             ((symbol-function 'display-images-p) (lambda (&optional _) nil))
             ((symbol-function 'expui-icons-svg-p) (lambda () nil))
             ((symbol-function 'window-body-width)
              (lambda (&optional _window _pixelwise) ,columns)))
     ,@body))

;;;; Standalone isolation & compatibility

(ert-deftest ai-commit-ui-submodule-does-not-depend-on-ai-islands ()
  (should-not (featurep 'ai-islands))
  (should-not (featurep 'ai-islands-git))
  (should (custom-variable-p 'git-islands-message-extra-actions))
  (should-not (default-value 'git-islands-message-extra-actions)))

(ert-deftest ai-commit-ui-standalone-default-preserves-mode-line-format ()
  (should (eq (eval (car (get 'git-islands-message-layout 'standard-value))) 'compact))
  (dolist (setting '(default none nil (" custom ") (:eval "personal")))
    (with-temp-buffer
      (let ((git-islands-message-layout 'compact)
            (git-islands-mode-line-format setting)
            (inherited (default-value 'mode-line-format)))
        (git-islands-message-mode)
        (should-not git-islands-message-footer-cookies)
        (pcase setting
          ('default (should (equal mode-line-format '(:eval (git-islands-default-mode-line)))))
          ('none (should-not mode-line-format))
          ('nil (should (equal mode-line-format inherited)))
          (_ (should (equal mode-line-format setting))))))))

;;;; Monospace editor & placeholder

(ert-deftest ai-commit-ui-editor-is-monospace-with-placeholder-and-rules ()
  (with-temp-buffer
    (let ((git-islands-message-layout 'footer))
      (git-islands-message-mode)
      (should (member 'git-islands-message-text (cdr (assq 'default face-remapping-alist))))
      (should (member 'tool-islands-header (cdr (assq 'header-line face-remapping-alist))))
      (should (= (length git-islands-message-footer-cookies) 3))
      (should (equal mode-line-format '(:eval (git-islands-message-footer-line))))
      (let ((placeholder (overlay-get git-islands-message-placeholder 'before-string)))
        (should (equal (substring-no-properties placeholder) "Commit Message"))
        (should (eq (get-text-property 0 'face placeholder) 'git-islands-message-placeholder)))
      (insert "Fix layout")
      (should-not (overlay-get git-islands-message-placeholder 'before-string))
      (erase-buffer)
      (should (equal (substring-no-properties
                      (overlay-get git-islands-message-placeholder 'before-string))
                     "Commit Message")))))

;;;; Top header: Amend last commit, History, extra actions, narrow collapse

(ert-deftest ai-commit-ui-gui-header-actions-and-collapse ()
  (save-window-excursion
    (delete-other-windows)
    (let* ((buf (generate-new-buffer " *ai-commit-ui-gui*"))
           (git-islands-message-layout 'footer)
           (git-islands-message-extra-actions nil))
      (unwind-protect
          (with-current-buffer buf
            (set-window-buffer (selected-window) buf)
            (git-islands-message-mode)
            ;; Default: no extra actions registered, only Amend last commit + history.
            (ai-commit-ui-test--with-gui 340
              (let ((header (git-islands-message-header)))
                (should (string-match-p "Amend last commit" header))
                (should (ai-commit-ui-test--find-span
                         header (lambda (_ props)
                                  (equal (plist-get props 'help-echo)
                                         "Commit Message History (C-c C-r)"))))
                (should-not (ai-commit-ui-test--find-span
                             header (lambda (_ props)
                                      (and (stringp (plist-get props 'help-echo))
                                           (string-match-p "Generate" (plist-get props 'help-echo))))))))
            ;; Registered extra action appears after history with SVG icon.
            (let* ((invoked nil)
                   (cmd (lambda () (interactive) (setq invoked (current-buffer))))
                   (git-islands-message-extra-actions
                    (list (list "actions/aiIntentionBulb" cmd "Generate Commit Message"))))
              (ai-commit-ui-test--with-gui 340
                (let* ((header (git-islands-message-header))
                       (hist-pos (ai-commit-ui-test--find-span
                                  header (lambda (_ props)
                                           (equal (plist-get props 'help-echo)
                                                  "Commit Message History (C-c C-r)"))))
                       (gen-pos (ai-commit-ui-test--find-span
                                 header (lambda (_ props)
                                          (equal (plist-get props 'help-echo)
                                                 "Generate Commit Message")))))
                  (should hist-pos)
                  (should gen-pos)
                  (should (< hist-pos gen-pos))
                  ;; Verify SVG image descriptor is attached on the icon glyph.
                  (should (ai-commit-ui-test--find-span
                           header (lambda (pos props)
                                    (and (>= pos gen-pos)
                                         (eq (car-safe (plist-get props 'display)) 'image)))))
                  ;; Clicking from another window selects the message window and runs COMMAND.
                  (let ((other (split-window-right)))
                    (with-selected-window other
                      (ai-commit-ui-test--click header gen-pos 'header-line
                                                (get-buffer-window buf))))
                  (should (eq invoked buf))))
              ;; Narrow GUI collapses "Amend last commit" -> "Amend", then checkbox only.
              (ai-commit-ui-test--with-gui 185
                (let ((header (git-islands-message-header)))
                  (should-not (string-match-p "Amend last commit" header))
                  (should (string-match-p "Amend" header))
                  (should (ai-commit-ui-test--find-span
                           header (lambda (_ props)
                                    (equal (plist-get props 'help-echo)
                                           "Generate Commit Message"))))))
              (ai-commit-ui-test--with-gui 110
                (let ((header (git-islands-message-header)))
                  (should-not (string-match-p "Amend" header))
                  (should (ai-commit-ui-test--find-span
                           header (lambda (_ props)
                                    (equal (plist-get props 'help-echo)
                                           "Amend the last commit (C-c C-a)"))))))))
        (kill-buffer buf)))))

(ert-deftest ai-commit-ui-tty-header-text-and-clicks ()
  (save-window-excursion
    (delete-other-windows)
    (let* ((buf (generate-new-buffer " *ai-commit-ui-tty*"))
           (git-islands-message-layout 'footer)
           (called nil)
           (gen-cmd (lambda () (interactive) (setq called t)))
           (git-islands-message-extra-actions
            (list (list "actions/aiIntentionBulb" gen-cmd "Generate Commit Message"))))
      (unwind-protect
          (with-current-buffer buf
            (set-window-buffer (selected-window) buf)
            (git-islands-message-mode)
            ;; Wide TTY renders full label and readable fallbacks.
            (ai-commit-ui-test--with-tty 50
              (let* ((header (git-islands-message-header))
                     (plain (substring-no-properties header))
                     (amend-pos (string-match "Amend last commit" plain))
                     (hist-pos (string-match "\\[History\\]" plain))
                     (gen-pos (string-match "\\[Generate\\]" plain)))
                (should amend-pos)
                (should hist-pos)
                (should gen-pos)
                (should (< hist-pos gen-pos))
                ;; Click Amend in TTY header.
                (should-not git-islands-message-amend)
                (cl-letf (((symbol-function 'git-islands-head-message) (lambda (_) "")))
                  (ai-commit-ui-test--click header amend-pos 'header-line (selected-window)))
                (should git-islands-message-amend)
                ;; Click registered Generate action in TTY header.
                (ai-commit-ui-test--click header gen-pos 'header-line (selected-window))
                (should called)))
            ;; Narrow TTY collapses Amend and action labels cleanly.
            (ai-commit-ui-test--with-tty 22
              (let ((plain (substring-no-properties (git-islands-message-header))))
                (should-not (string-match-p "Amend last commit" plain))
                (should (string-match-p "Amend" plain))
                (should (string-match-p "\\[H\\]" plain))
                (should (string-match-p "\\[G\\]" plain)))))
        (kill-buffer buf)))))

;;;; Footer mode line: outlined buttons, narrow collapse, GUI & TTY click events

(ert-deftest ai-commit-ui-gui-footer-outlined-buttons-collapse-and-clicks ()
  (save-window-excursion
    (delete-other-windows)
    (let* ((buf (generate-new-buffer " *ai-commit-ui-footer-gui*"))
           (git-islands-message-layout 'footer)
           (git-islands-message-footer-function #'identity)
           (commits nil))
      (unwind-protect
          (with-current-buffer buf
            (set-window-buffer (selected-window) buf)
            (git-islands-message-mode)
            (cl-letf (((symbol-function 'git-islands-message-commit)
                       (lambda (&optional push) (interactive) (push (if push 'push 'commit) commits))))
              ;; Wide GUI: both outlined SVG buttons with stroke.
              (ai-commit-ui-test--with-gui 340
                (let* ((footer (git-islands-message-footer))
                       (commit-pos (string-match "Commit" footer))
                       (push-pos (string-match "Commit and Push…" footer))
                       (commit-img (get-text-property commit-pos 'display footer))
                       (push-img (get-text-property push-pos 'display footer)))
                  (should commit-pos)
                  (should push-pos)
                  (should (< commit-pos push-pos))
                  (should (eq (car-safe commit-img) 'image))
                  (should (eq (car-safe push-img) 'image))
                  (should (string-match-p "stroke=" (plist-get (cdr commit-img) :data)))
                  (should (string-match-p "stroke=" (plist-get (cdr push-img) :data)))
                  (should (eql (plist-get (cdr commit-img) :scale) 1))
                  ;; Click both mode-line buttons.
                  (ai-commit-ui-test--click footer commit-pos 'mode-line (selected-window))
                  (ai-commit-ui-test--click footer push-pos 'mode-line (selected-window))
                  (should (equal (nreverse commits) '(commit push)))))
              ;; Narrow GUI: Commit stays text button, Push collapses to vcs/push icon button.
              (setq commits nil)
              (ai-commit-ui-test--with-gui 180
                (let* ((footer (git-islands-message-footer))
                       (push-pos (ai-commit-ui-test--find-span
                                  footer (lambda (_ props)
                                           (equal (plist-get props 'help-echo)
                                                  "Commit and Push (C-c C-p / s-M-k)")))))
                  (should (string-match-p "Commit" footer))
                  (should-not (string-match-p "Commit and Push…" footer))
                  (should push-pos)
                  (ai-commit-ui-test--click footer push-pos 'mode-line (selected-window))
                  (should (equal commits '(push)))))
              ;; Ultra-narrow GUI: both collapse to expui icons, still clickable.
              (setq commits nil)
              (ai-commit-ui-test--with-gui 95
                (let* ((footer (git-islands-message-footer))
                       (commit-pos (ai-commit-ui-test--find-span
                                    footer (lambda (_ props)
                                             (equal (plist-get props 'help-echo)
                                                    "Commit (C-c C-c / s-RET)"))))
                       (push-pos (ai-commit-ui-test--find-span
                                  footer (lambda (_ props)
                                           (equal (plist-get props 'help-echo)
                                                  "Commit and Push (C-c C-p / s-M-k)")))))
                  (should-not (string-match-p "Commit" footer))
                  (should commit-pos)
                  (should push-pos)
                  (ai-commit-ui-test--click footer commit-pos 'mode-line (selected-window))
                  (ai-commit-ui-test--click footer push-pos 'mode-line (selected-window))
                  (should (equal (nreverse commits) '(commit push)))))))
        (kill-buffer buf)))))

(ert-deftest ai-commit-ui-tty-footer-buttons-collapse-and-clicks ()
  (save-window-excursion
    (delete-other-windows)
    (let* ((buf (generate-new-buffer " *ai-commit-ui-footer-tty*"))
           (git-islands-message-layout 'footer)
           (commits nil))
      (unwind-protect
          (with-current-buffer buf
            (set-window-buffer (selected-window) buf)
            (git-islands-message-mode)
            (cl-letf (((symbol-function 'git-islands-message-commit)
                       (lambda (&optional push) (interactive) (push (if push 'push 'commit) commits))))
              ;; Wide TTY: [Commit] [Commit and Push…]
              (ai-commit-ui-test--with-tty 40
                (let* ((footer (git-islands-message-footer))
                       (plain (substring-no-properties footer))
                       (commit-pos (string-match "\\[Commit\\]" plain))
                       (push-pos (string-match "\\[Commit and Push…\\]" plain)))
                  (should commit-pos)
                  (should push-pos)
                  (ai-commit-ui-test--click footer commit-pos 'mode-line (selected-window))
                  (ai-commit-ui-test--click footer push-pos 'mode-line (selected-window))
                  (should (equal (nreverse commits) '(commit push)))))
              ;; Narrow TTY: [Commit] [Push…]
              (ai-commit-ui-test--with-tty 22
                (let ((plain (substring-no-properties (git-islands-message-footer))))
                  (should (string-match-p "\\[Commit\\]" plain))
                  (should (string-match-p "\\[Push…\\]" plain))))
              ;; Ultra-narrow TTY: [C] [P]
              (setq commits nil)
              (ai-commit-ui-test--with-tty 11
                (let* ((footer (git-islands-message-footer))
                       (plain (substring-no-properties footer))
                       (c-pos (string-match "\\[C\\]" plain))
                       (p-pos (string-match "\\[P\\]" plain)))
                  (should c-pos)
                  (should p-pos)
                  (ai-commit-ui-test--click footer c-pos 'mode-line (selected-window))
                  (ai-commit-ui-test--click footer p-pos 'mode-line (selected-window))
                  (should (equal (nreverse commits) '(commit push)))))))
        (kill-buffer buf)))))

;;;; History picker & keyboard bindings

(ert-deftest ai-commit-ui-history-picker-and-keyboard-bindings ()
  (with-temp-buffer
    (let ((git-islands-message-layout 'footer)
          (git-islands-message-history nil))
      (git-islands-message-mode)
      ;; Keybindings remain usable without a mouse.
      (should (eq (lookup-key git-islands-message-mode-map (kbd "C-c C-c"))
                  #'git-islands-message-commit))
      (should (eq (lookup-key git-islands-message-mode-map (kbd "s-<return>"))
                  #'git-islands-message-commit))
      (should (eq (lookup-key git-islands-message-mode-map (kbd "C-c C-p"))
                  #'git-islands-message-commit-and-push))
      (should (eq (lookup-key git-islands-message-mode-map (kbd "s-M-k"))
                  #'git-islands-message-commit-and-push))
      (should (eq (lookup-key git-islands-message-mode-map (kbd "C-c C-a"))
                  #'git-islands-message-toggle-amend))
      (should (eq (lookup-key git-islands-message-mode-map (kbd "C-c C-r"))
                  #'git-islands-message-choose-history))
      ;; Empty history signals a clear user-error.
      (should-error (git-islands-message-choose-history) :type 'user-error)
      ;; Multi-line and duplicate subjects preserve order and restore full text.
      (setq git-islands-message-history
            '("Fix bug\n\nSecond version"
              "Fix bug\n\nFirst version"
              "Initial commit"))
      (let (seen-candidates)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt table &rest _)
                     (setq seen-candidates (all-completions "" table))
                     (nth 1 seen-candidates))))
          (git-islands-message-choose-history))
        (should (equal seen-candidates
                       '("Fix bug …" "Fix bug … (2)" "Initial commit")))
        (should (equal (buffer-string) "Fix bug\n\nFirst version"))
        (should (= git-islands-message-history-index 1))))))

;;;; Root configuration: init-git + islands/status mode-line chrome

(ert-deftest ai-commit-ui-root-config-selects-footer-and-overrides-thin-mode-line ()
  (let ((saved-layout git-islands-message-layout)
        (saved-footer-fn git-islands-message-footer-function))
    (unwind-protect
        (progn
          (require 'frame-setting)
          (require 'init-keys)
          (require 'init-islands)
          (require 'init-git)
          (should (eq git-islands-message-layout 'footer))
          (should (eq git-islands-message-footer-function #'my/git-message-footer))
          ;; When my/islands-mode and my/status-mode's ultra-thin mode-line
          ;; pixels (8) are active, my/git-message-footer temporarily clears
          ;; my/ui-mode-line-pixels so the commit footer keeps its full button
          ;; height and bottom-right corner.
          (let ((my/islands-mode t)
                (my/ui-mode-line-pixels 8)
                observed-pixels)
            (cl-letf (((symbol-function 'my/islands--status)
                       (lambda (format)
                         (setq observed-pixels my/ui-mode-line-pixels)
                         (list 'left-corner format 'right-corner))))
              (should (equal (my/git-message-footer "FOOTER")
                             '(left-corner "FOOTER" right-corner)))
              (should-not observed-pixels))
            ;; Global ultra-thin setting for other windows is untouched.
            (should (= my/ui-mode-line-pixels 8)))
          ;; When my/islands-mode is off, the footer passes through unchanged.
          (let ((my/islands-mode nil))
            (should (equal (my/git-message-footer "FOOTER") "FOOTER"))))
      (setq git-islands-message-layout saved-layout
            git-islands-message-footer-function saved-footer-fn))))

(provide 'ai-commit-ui-tests)
;;; ai-commit-ui-tests.el ends here
