;;; git-hunk-popup.el --- Window-local Git change previews -*- lexical-binding: t; -*-

(require 'diff-hl-show-hunk-inline)
(require 'diff-hl-show-hunk-posframe)
(require 'face-remap)
(require 'posframe)
(require 'tool-islands)

(defun my/diff-hl--buttons (buttons)
  "Draw BUTTONS as in the tool windows, but act only on release.
A press must not move or dismiss the popup under the pointer, and
dragging away must cancel an action such as Revert."
  (let ((pad (tool-islands-space 7)))
    (concat
     (mapconcat
      (pcase-lambda (`(,icon ,command ,help))
        (let ((map (make-sparse-keymap)))
          (define-key map [header-line down-mouse-1] #'ignore)
          (define-key map [header-line drag-mouse-1] #'ignore)
          (define-key map [header-line mouse-1] command)
          (propertize (concat pad (expui-icons-icon icon :face 'tool-islands-neutral-icon) pad)
                      'local-map map 'help-echo help 'pointer 'hand
                      'mouse-face 'tool-islands-toolbar-hover)))
      buttons "")
     (tool-islands-space tool-islands-toolbar-margin))))

(defun my/diff-hl--toolbar (width line added removed)
  "Build the preview toolbar for WIDTH pixels, LINE and ADDED/REMOVED counts."
  (let* ((nav (my/diff-hl--buttons
               '(("general/up" diff-hl-show-hunk-previous "Previous change (p)")
                 ("general/down" diff-hl-show-hunk-next "Next change (n)"))))
         (actions
          (my/diff-hl--buttons
           (append
            (when (> removed 0)
              '(("general/copy" diff-hl-show-hunk-copy-original-text "Copy original (c)")))
            '(("vcs/diff" diff-hl-show-hunk-ediff "Open Ediff (e)")
              ("vcs/revert" diff-hl-show-hunk-revert-hunk "Revert change (r)"))
            (unless diff-hl-show-staged-changes
              '(("general/add" diff-hl-show-hunk-stage-hunk "Stage change (S)"))))))
         (close (my/diff-hl--buttons '(("general/close" diff-hl-show-hunk-hide "Close (q)"))))
         (label (propertize (format "  Line %d   " line)
                            'face '(:inherit (tool-islands-font shadow) :height 0.92)))
         (counts (concat
                  (when (> added 0)
                    (propertize (format "+%d" added) 'face '(:inherit success :height 0.92)))
                  (when (and (> added 0) (> removed 0)) "  ")
                  (when (> removed 0)
                    (propertize (format "−%d" removed) 'face '(:inherit error :height 0.92)))))
         (right (string-pixel-width (concat actions close)))
         (room (- width right (string-pixel-width nav) 16)))
    ;; Drop the line label first, then the counts.  Keep Close reachable
    ;; even when a split is too narrow for a full set of controls.
    (concat
     (propertize " " 'display '(space :width (6) :height 1.55 :ascent 70))
     (when (>= room 0) nav)
     (when (>= room (string-pixel-width (concat label counts))) label)
     (when (>= room (string-pixel-width counts)) counts)
     (if (> width (+ right 10))
         (concat (propertize " " 'display `(space :align-to (- right (,right)))) actions)
       (propertize " " 'display `(space :align-to (- right (,(string-pixel-width close))))))
     close)))

(defun my/diff-hl--style (columns line)
  "Style the preview for source LINE and return its width up to COLUMNS.
Keep the underlying patch intact for selection and Copy original."
  (font-lock-mode -1)
  (face-remap-add-relative 'default :height 0.9)
  (face-remap-add-relative 'header-line :underline
                           (face-attribute 'tool-islands-header :underline nil t))
  ;; Keep the buffer read-only, but let the popup own p/n, r and q.
  (setq-local diff-mode-read-only nil
              line-spacing '(0.15 . 0.15)
              word-wrap t
              word-wrap-by-category t
              truncate-partial-width-windows nil
              buffer-quit-function #'diff-hl-show-hunk--posframe-hide)
  (use-local-map diff-hl-show-hunk-posframe--transient-mode-map)
  (let ((added 0) (removed 0) (width (min 54 columns))
        (ink (face-foreground 'default nil t)))
    (save-excursion
      (with-silent-modifications
        (goto-char (point-min))
        (while (not (eobp))
          (let* ((start (point))
                 (kind (pcase (char-after)
                         (?+ (cl-incf added) 'diff-added)
                         (?- (cl-incf removed) 'diff-removed))))
            ;; Allow for the wider sign gutter and two columns at the right.
            ;; Stop measuring once the preview reaches the wrapping limit.
            (when (< width columns)
              (end-of-line)
              (setq width (min columns (max width (+ 5 (current-column))))))
            (forward-line 1)
            ;; Prefixes are outside the text Emacs considers for word wrap.
            (put-text-property start (point) 'wrap-prefix (propertize "    " 'face kind))
            (put-text-property start (point) 'line-prefix
                               (propertize (pcase kind
                                             ('diff-added " +  ")
                                             ('diff-removed " −  ")
                                             (_ "    "))
                                           'face kind))
            (put-text-property start (point) 'face
                               (if kind `(:inherit ,kind :foreground ,ink :extend t) 'shadow))
            (when kind (put-text-property start (1+ start) 'display ""))))))
    (setq-local header-line-format
                (when diff-hl-show-hunk-posframe-show-header-line
                  (my/diff-hl--toolbar (* width (frame-char-width)) line added removed)))
    width))

(defun my/diff-hl--popup-height (info)
  "Account for the rendered toolbar before positioning the child in INFO.
On its first fit Emacs estimates the header using the default font.
Fit the wrapped text once on opening, bounded by the source window."
  (let* ((frame (plist-get info :posframe))
         (window (frame-root-window frame))
         (available (max 1 (- (window-body-height (plist-get info :parent-window) t) 2)))
         (header (cdr (window-text-pixel-size window 1 1 nil nil t t)))
         (row (window-default-line-height window))
         ;; Y-LIMIT bounds just the body.  Let Emacs stop at a row boundary
         ;; and return the total including the toolbar, even on a short split.
         (body (min (max 1 (- available header))
                    (max (* 3 row) (- (plist-get info :height-limit) header))))
         ;; Measure one row past the limit first.  A tight Y-LIMIT can
         ;; drop the descent of a taller final line in mixed CJK text.
         (text (cdr (window-text-pixel-size window nil nil nil (+ body row) t)))
         (target (if (<= text (+ body header)) text
                   (min available (cdr (window-text-pixel-size window nil nil nil body t))))))
    (unless (= target (frame-text-height frame))
      (set-frame-height frame target nil t))
    (frame-pixel-height frame)))

(defun my/diff-hl--position (info)
  "Anchor the popup inside the source text column described by INFO."
  (let* ((window (plist-get info :parent-window))
         (edges (window-inside-pixel-edges window))
         (top (nth 1 edges))
         (bottom (nth 3 edges))
         (height (my/diff-hl--popup-height info))
         (pos (posn-at-point (plist-get info :position) window))
         (y (+ top (or (cdr (posn-x-y pos)) 0)))
         (below (+ y (max (or (cdr (posn-object-width-height pos)) 0)
                          (window-default-line-height window)) 5)))
    (cons (car edges)
          (max top (if (<= (+ below height) bottom) below (- y height 5))))))

(defun my/diff-hl-show-hunk (buffer line)
  "Show BUFFER at the change in the selected window, or inline at LINE on TTY."
  (if (not (and (display-graphic-p) (posframe-workable-p)))
      (diff-hl-show-hunk-inline buffer line)
    (let* ((width (window-body-width nil t))
           ;; Reserve both one-pixel borders inside the editor's text column.
           (columns (max 1 (min 96 (/ (- width 2) (frame-char-width)))))
           (rows (max 2 (min 18 (/ (window-body-height nil t)
                                   (* 2 (frame-char-height))))))
           (source-line (line-number-at-pos nil t))
           (min-columns (with-current-buffer buffer
                          (my/diff-hl--style columns source-line)))
           (posframe-mouse-banish-function #'ignore))
      (setq diff-hl-show-hunk--original-frame (selected-frame)
            diff-hl-show-hunk--hide-function #'diff-hl-show-hunk--posframe-hide
            diff-hl-show-hunk--frame
            (posframe-show
             buffer :position (point) :poshandler #'my/diff-hl--position
             :poshandler-extra-info (list :height-limit (* rows (frame-char-height)))
             :window-point (with-current-buffer buffer (point))
             :accept-focus t :cursor nil :lines-truncate nil
             :min-width min-columns :max-width columns :max-height rows
             :internal-border-width 1
             :respect-header-line diff-hl-show-hunk-posframe-show-header-line
             ;; A one-cell frame cannot measure multiline text with a header.
             :override-parameters '((height . 4) (width . 54) (drag-with-header-line . t)
                                    (drag-internal-border . t))))
      (diff-hl-show-hunk-posframe--transient-mode 1))))

(provide 'git-hunk-popup)
;;; git-hunk-popup.el ends here
