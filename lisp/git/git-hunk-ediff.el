;;; git-hunk-ediff.el --- Compare a change in the editor -*- lexical-binding: t; -*-

;; Ediff owns the difference regions and refinement.  Only this entry point
;; replaces its control panel and layout.  Both panes are private snapshots:
;; Ediff can widen, change the mode line and add overlays without touching
;; the live editor, even when that file is visible in another frame.

(require 'ediff)
(require 'ediff-util)
(require 'git-hunk-popup)
(require 'git-islands-diff)

(cl-defstruct (my/compare (:constructor my/compare-create))
  frame configuration source file tick point left right control stacked closing)

(defvar-local my/compare-session nil)
(defvar-local my/compare--header-cache nil)
(defvar-local my/compare--snapshot-tick nil)

(defun my/compare--active ()
  "Resolve toolbar clicks even when a side window still has focus."
  (or (frame-parameter nil 'my/compare)
      (user-error "No comparison in this frame")))

(defvar my/compare-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (key '("q" "<escape>" "C-c C-k"))
      (keymap-set map key #'my/compare-close))
    (dolist (key '("n" "<f7>"))
      (keymap-set map key #'my/compare-next))
    (dolist (key '("p" "S-<f7>"))
      (keymap-set map key #'my/compare-previous))
    (keymap-set map "r" #'my/compare-revert)
    map))

(define-minor-mode my/compare-mode
  "Navigate the two read-only panes of a change comparison."
  :keymap my/compare-mode-map)

(defun my/compare--header (session left width position)
  "Build one half of SESSION's toolbar for LEFT, WIDTH and POSITION."
  (let* ((stacked (my/compare-stacked session))
         (actions
          (concat
           (when (and left (>= width 240))
             (concat (tool-islands-ui-text position 'tool-islands-dim)
                     (tool-islands-space 8)))
           (when (and left (>= width (if stacked 160 90)))
             (my/diff-hl--buttons
              '(("general/up" my/compare-previous "Previous change (p)")
                ("general/down" my/compare-next "Next change (n)"))))
           (when (if stacked left (not left))
             (my/diff-hl--buttons
              (append (when (>= width 90)
                        '(("vcs/revert" my/compare-revert "Revert selected change (r)")))
                      '(("general/close" my/compare-close "Close (Esc)")))))))
         (title (concat (propertize (if left "Original" "Current") 'face 'tool-islands-title)
                        (tool-islands-ui-text
                         (concat "   " (or (buffer-name (my/compare-source session)) ""))
                         'tool-islands-dim))))
    (concat (propertize " " 'display (tool-islands-header-space '(12)))
            (git-islands-diff-header-fit title (max 0 (- width (string-pixel-width actions) 12)))
            (tool-islands-at-right actions (tool-islands-line-end)))))

(defun my/compare-header ()
  "Reuse the measured header during pixel scrolling."
  (let* ((session my/compare-session)
         (left (eq (current-buffer) (my/compare-left session)))
         (width (- (window-body-width nil t) 24 (tool-islands-line-end-inset)))
         (position (and left (with-current-buffer (my/compare-control session)
                               (format "%d / %d" (1+ ediff-current-difference)
                                       ediff-number-of-differences))))
         (key (list width position (frame-parameter nil 'font) custom-enabled-themes)))
    (unless (equal key (car my/compare--header-cache))
      (setq my/compare--header-cache
            (cons key (my/compare--header session left width position))))
    (tool-islands-header-line (cdr my/compare--header-cache))))

(defun my/compare--snapshot (buffer original session left)
  "Put ORIGINAL's full source in BUFFER, the LEFT or right pane of SESSION."
  (let ((mode (buffer-local-value 'major-mode (my/compare-source session))))
    (with-current-buffer buffer
      (insert (with-current-buffer original
                (save-restriction
                  (widen)
                  (buffer-substring-no-properties (point-min) (point-max)))))
      (goto-char (point-min))
      ;; Keep syntax coloring, without starting LSP, prose rendering or VC.
      (delay-mode-hooks (funcall mode))
      (font-lock-mode 1)
      (setq-local my/compare-session session
                  tab-line-exclude t
                  display-line-numbers t
                  truncate-lines nil
                  truncate-partial-width-windows nil
                  buffer-read-only t
                  header-line-format '(:eval (my/compare-header)))
      (visual-line-mode 1)
      (my/compare-mode 1)
      (tool-islands-header-style t)
      (dolist (kind '(even odd current fine))
        (let ((face (intern (format "ediff-%s-diff-%s" kind (if left "A" "B"))))
              (color (pcase kind
                       ('fine (if left 'diff-refine-removed 'diff-refine-added))
                       (_ (if left 'diff-removed 'diff-added)))))
          (face-remap-set-base
           face :extend (not (eq kind 'fine))
           :background (if (memq kind '(even odd))
                           (if left "#FDF4F5" "#F5FAF5")
                         (face-background color nil t)))))
      (setq my/compare--snapshot-tick (buffer-chars-modified-tick))
      (set-buffer-modified-p nil)
      (buffer-disable-undo))))

(defun my/compare--layout (a b _c control)
  "Show A and B once.  Ediff also calls this on every recenter.
The hidden CONTROL buffer never needs a window."
  (with-current-buffer control
    (unless ediff-window-A
      (let ((main (window-main-window)))
        (unless (eq main (selected-window))
          (delete-other-windows-internal (selected-window) main)))
      (setq ediff-window-A (selected-window))
      (set-window-buffer ediff-window-A a)
      (setf (my/compare-stacked my/compare-session) (< (window-width ediff-window-A) 94))
      (setq ediff-window-B (if (my/compare-stacked my/compare-session)
                               (split-window-below)
                             (split-window-right)))
      (set-window-buffer ediff-window-B b)
      (select-window ediff-window-B))))

(defun my/compare--panel (session)
  "Check SESSION's panes before allowing Ediff to move either window."
  (with-current-buffer (my/compare-control session)
    (unless (and (window-live-p ediff-window-A) (window-live-p ediff-window-B)
                 (eq (window-buffer ediff-window-A) ediff-buffer-A)
                 (eq (window-buffer ediff-window-B) ediff-buffer-B))
      (user-error "Comparison layout changed. Close with M-x my/compare-close"))
    (dolist (buffer (list ediff-buffer-A ediff-buffer-B))
      (with-current-buffer buffer
        (unless (= my/compare--snapshot-tick (buffer-chars-modified-tick))
          (user-error "Comparison edited. Reopen it to refresh"))))
    (current-buffer)))

(defun my/compare--refresh ()
  "Align the selected change even with wrapped lines of different lengths."
  (dolist (side '(A B))
    (let ((window (if (eq side 'A) ediff-window-A ediff-window-B))
          (pos (ediff-get-diff-posn side 'beg)))
      (with-selected-window window
        ;; Ediff prepends A/B labels to the Islands bottom edges.
        (kill-local-variable 'mode-line-format)
        (goto-char pos)
        (recenter (/ (window-body-height) 3))
        (force-mode-line-update)))))

(defun my/compare--move (delta)
  "Move DELTA changes without stepping outside the difference vector."
  (with-current-buffer (my/compare--panel (my/compare--active))
    (let ((target (+ ediff-current-difference delta)))
      (if (<= 0 target (1- ediff-number-of-differences))
          (progn (ediff-jump-to-difference (1+ target)) (my/compare--refresh))
        (message "No more changes")))))

(defun my/compare-next ()
  "Select the next difference."
  (interactive)
  (my/compare--move 1))

(defun my/compare-previous ()
  "Select the previous difference."
  (interactive)
  (my/compare--move -1))

(defun my/compare--replace (start end text)
  "Replace START through END with TEXT without moving point."
  (save-excursion
    (goto-char start)
    (delete-region start end)
    (insert text)))

(defun my/compare--apply (session start end old text)
  "Replace OLD with TEXT in SESSION's source only if it still matches."
  (let ((source (my/compare-source session)))
    (unless (buffer-live-p source) (user-error "Source buffer closed"))
    (with-current-buffer source
      (save-restriction
        (widen)
        (barf-if-buffer-read-only)
        (unless (and (equal (my/compare-file session) buffer-file-name)
                     (= (my/compare-tick session) (buffer-chars-modified-tick))
                     (<= (point-min) start end (point-max))
                     (equal old (buffer-substring-no-properties start end)))
          (user-error "Source changed. Reopen the comparison"))
        (undo-boundary)
        (atomic-change-group (my/compare--replace start end text))
        (undo-boundary)
        (setf (my/compare-tick session) (buffer-chars-modified-tick))))))

(defun my/compare-revert ()
  "Revert exactly the selected difference in the unsaved source buffer."
  (interactive)
  (let* ((session (my/compare--active))
         (source (my/compare-source session)))
    (unless (buffer-live-p source) (user-error "Source buffer closed"))
    (with-current-buffer (my/compare--panel session)
      (let* ((index ediff-current-difference)
             (start (ediff-get-diff-posn 'B 'beg))
             (end (ediff-get-diff-posn 'B 'end))
             (old (with-current-buffer ediff-buffer-B
                    (buffer-substring-no-properties start end)))
             (a-start (ediff-get-diff-posn 'A 'beg))
             (a-end (ediff-get-diff-posn 'A 'end))
             (text (with-current-buffer ediff-buffer-A
                     (buffer-substring-no-properties a-start a-end))))
        (when (y-or-n-p (format "Revert change %d in %s? " (1+ index) (buffer-name source)))
          (my/compare--panel session)
          (my/compare--apply session start end old text)
          ;; Never leave stale Ediff positions usable after an interrupted refresh.
          (let (refreshed)
            (unwind-protect
                (progn
                  (with-current-buffer ediff-buffer-B
                    (let ((inhibit-read-only t))
                      (my/compare--replace start end text)
                      (setq my/compare--snapshot-tick (buffer-chars-modified-tick))
                      (set-buffer-modified-p nil)))
                  (ediff-update-diffs)
                  (when (> ediff-number-of-differences 0)
                    (ediff-jump-to-difference (min (1+ index) ediff-number-of-differences))
                    (my/compare--refresh)
                    (setq refreshed t)))
              (unless refreshed (my/compare--stop session)))))))))

(defun my/compare--finish (session &optional dying)
  "Release SESSION after Ediff cleanup, skipping a buffer already DYING."
  (let ((frame (my/compare-frame session))
        (point (my/compare-point session)))
    (when (and (frame-live-p frame)
               (eq session (frame-parameter frame 'my/compare)))
      (when (my/compare-configuration session)
        ;; Keep the workspace save guard through restoration and frame deletion.
        (unwind-protect
            (with-demoted-errors "Comparison layout restoration: %S"
              (set-window-configuration (my/compare-configuration session)
                                        (not (eq frame (selected-frame))))
              (let ((window (frame-selected-window frame)))
                (when (eq (window-buffer window) (marker-buffer point))
                  (set-window-point window point))))
          (set-frame-parameter frame 'my/compare nil))))
    (set-marker point nil)
    (dolist (buffer (list (my/compare-left session) (my/compare-right session)
                          (my/compare-control session)))
      (when (and (buffer-live-p buffer) (not (eq buffer dying)))
        (with-demoted-errors "Comparison buffer cleanup: %S"
          (kill-buffer buffer))))))

(defun my/compare--stop (session &optional dying)
  "End SESSION once, including when a comparison buffer is DYING."
  (unless (my/compare-closing session)
    (setf (my/compare-closing session) t)
    (let ((control (my/compare-control session))
          (ediff-grab-mouse nil))
      (unwind-protect
          (when (and (buffer-live-p control) (memq control ediff-session-registry))
            (with-current-buffer control
              (ediff-really-quit nil)))
        (my/compare--finish session dying)))))

(defun my/compare-close ()
  "Close the comparison and return to the original editor layout."
  (interactive)
  (my/compare--stop (my/compare--active)))

(defun my/compare--killed ()
  (my/compare--stop my/compare-session (current-buffer)))

(defun my/compare--frame-deleted (frame)
  (when-let* ((session (frame-parameter frame 'my/compare)))
    (setf (my/compare-configuration session) nil)
    (my/compare--stop session)))

(add-hook 'delete-frame-functions #'my/compare--frame-deleted)

(defun my/compare--read-reference (buffer)
  "Read diff-hl's comparison base into private BUFFER.
The stock Ediff entry point visits the revision and marks even an
already open revision buffer unmodified and read-only."
  (let* ((file (or (diff-hl--buffer-file-name) (user-error "No current file")))
         (backend (or (vc-backend file) (user-error "File is not versioned"))))
    (if (and (diff-hl--use-git-index-base-p backend)
             (not diff-hl-highlight-reference-function))
        (let* ((object (or (diff-hl-git-index-object-name file)
                           (user-error "No index entry for this file")))
               (path (diff-hl-git-index-revision file object)))
          (with-current-buffer buffer (insert-file-contents path)))
      (let ((rev (or diff-hl-reference-revision
                     (assoc-default backend diff-hl-head-revision-alist)
                     (diff-hl-working-revision file backend)
                     (user-error "No reference revision"))))
        (vc-find-revision-no-save file (diff-hl-resolved-revision backend rev)
                                  backend buffer)))))

(defun my/compare--start (session)
  "Start Ediff on SESSION's snapshots."
  (with-temp-buffer
    (let ((ref (current-buffer)))
      (with-current-buffer (my/compare-source session)
        (my/compare--read-reference ref))
      (my/compare--snapshot (my/compare-left session) ref session t)))
  (my/compare--snapshot (my/compare-right session) (my/compare-source session) session nil)
  (let ((case-fold-search nil))
    (when (zerop (compare-buffer-substrings (my/compare-left session) nil nil
                                           (my/compare-right session) nil nil))
      (user-error "No differences")))
  (let* ((ediff-grab-mouse nil)
         (ediff-mode-hook
          (cons (lambda ()
                  (setf (my/compare-control session) (current-buffer))
                  (setq-local my/compare-session session
                              tab-line-exclude t
                              ediff-window-setup-function #'my/compare--layout
                              ediff-select-control-window-on-setup nil))
                ediff-mode-hook)))
    (ediff-buffers (my/compare-left session) (my/compare-right session))
    (with-current-buffer (my/compare-control session)
      (when (zerop ediff-number-of-differences)
        (user-error "No differences"))
      (ediff-jump-to-difference
       (max 1 (ediff-diff-at-point 'B (marker-position (my/compare-point session)))))
      (my/compare--refresh)
      (dolist (buffer (list ediff-buffer-A ediff-buffer-B (current-buffer)))
        (with-current-buffer buffer
          (add-hook 'kill-buffer-hook #'my/compare--killed nil t))))))

(defun my/compare--check-frame (frame)
  "Reject a second temporary comparison layout on FRAME."
  (when (frame-parameter frame 'my/compare)
    (user-error "Close the current comparison first with M-x my/compare-close")))

(add-hook 'git-islands-diff-before-open-hook #'my/compare--check-frame)

(defun my/compare-open ()
  "Show the current diff-hl change in the main editor area."
  (when (or (frame-parent) (window-parameter nil 'window-side) (window-dedicated-p))
    (user-error "Open the comparison from an editor window"))
  (when (or (frame-parameter nil 'git-islands-diff)
            (frame-parameter nil 'git-islands-merge))
    (user-error "Close the current Git comparison or merge first"))
  (run-hook-with-args 'git-islands-diff-before-open-hook (selected-frame))
  (let ((session (my/compare-create
                  :frame (selected-frame) :configuration (current-window-configuration)
                  :source (current-buffer) :file buffer-file-name
                  :tick (buffer-chars-modified-tick)
                  :point (point-marker)
                  :left (generate-new-buffer "*Original*")
                  :right (generate-new-buffer "*Current*")))
        started)
    (set-frame-parameter nil 'my/compare session)
    (unwind-protect
        (progn
          (my/compare--start session)
          (set-buffer (window-buffer))
          (setq started t))
      (unless started (my/compare--stop session)))))

(provide 'git-hunk-ediff)
;;; git-hunk-ediff.el ends here
