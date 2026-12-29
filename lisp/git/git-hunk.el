;;; git-hunk.el --- Preview the change at a fringe marker -*- lexical-binding: t; -*-

(require 'diff-hl-show-hunk)
(require 'diff-mode)

(defun my/diff-hl--goto-empty-hunk (overlay)
  "Keep a zero-width deletion at its anchor when leaving the preview.
Upstream moves to END - 1, which can make Revert select an earlier hunk."
  (when (and (overlayp overlay)
             (eq (overlay-buffer overlay) (current-buffer))
             (= (overlay-start overlay) (overlay-end overlay)))
    (goto-char (overlay-start overlay))))

(advice-add 'diff-hl-show-hunk--goto-hunk-overlay :before-until
            #'my/diff-hl--goto-empty-hunk)

(defun my/diff-hl--hunk-at-line (line)
  "Find absolute source LINE in the current single-file, zero-context diff.
Return (BODY OFFSET), with a zero-based offset among added lines, or
nil for the offset of a deletion.  Return nil for a stale marker."
  (goto-char (point-min))
  (catch 'found
    (while (re-search-forward diff-hunk-header-re-unified nil t)
      (let* ((start (string-to-number (match-string 3)))
             (count (string-to-number (or (match-string 4) "1")))
             (offset (- line start)))
        ;; diff-hl marks a deletion on the line following the removed text.
        (when (if (zerop count) (= offset 1) (<= 0 offset (1- count)))
          (forward-line 1)
          (let ((beg (point)))
            ;; Stop before the next header or the diff sentinel's summary.
            ;; Keep "\ No newline at end of file" with its change.
            (while (looking-at "[-+\\\\]") (forward-line 1))
            (when (> (point) beg)
              (throw 'found (list (buffer-substring-no-properties beg (point))
                                  (and (> count 0) offset))))))))))

(defun my/diff-hl-hunk-buffer ()
  "Build a preview from the fresh diff without switching editor buffers.
Upstream searches backward from an approximate position.  Before the
first hunk that search fails and the file headers become the preview."
  (let* ((file (diff-hl--buffer-file-name))
         (dest diff-hl-show-hunk-diff-buffer-name)
         (line (line-number-at-pos nil t))
         (diff-hl-update-async nil)
         (hunk
          (save-excursion
            (save-restriction
              (widen)
              (if (buffer-modified-p)
                  (diff-hl-diff-buffer-with-reference file dest)
                (diff-hl-changes-buffer file (vc-backend file) nil dest))
              (with-current-buffer dest
                (my/diff-hl--hunk-at-line line))))))
    (unless hunk
      ;; A second click can leave the previous toolbar active.  Clear its
      ;; return target before hiding it so we stay at the new click.
      (when diff-hl-show-hunk--original-overlay
        (delete-overlay diff-hl-show-hunk--original-overlay))
      (setq diff-hl-show-hunk--original-overlay nil
            diff-hl-show-hunk--original-window nil
            diff-hl-show-hunk--original-buffer nil
            diff-hl-show-hunk--original-content nil)
      (when diff-hl-show-hunk--hide-function
        (diff-hl-show-hunk-hide))
      (when diff-hl-mode (diff-hl-update))
      (user-error "No current change at this line"))
    (with-current-buffer (get-buffer-create diff-hl-show-hunk-buffer-name)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (car hunk)))
      (diff-mode)
      (read-only-mode 1)
      (diff-hl-show-hunk--fill-original-content (car hunk))
      (goto-char (point-min))
      (when (cadr hunk)
        (re-search-forward "^\\+" nil t (1+ (cadr hunk)))
        (beginning-of-line))
      (list (current-buffer) (line-number-at-pos)))))

(advice-add 'diff-hl-show-hunk-buffer :override #'my/diff-hl-hunk-buffer)

(autoload 'my/compare-open "git-hunk-ediff")

(defun my/diff-hl-ediff (original)
  "Use the editor for GUI comparisons, leaving ORIGINAL in charge on TTY."
  (if (display-graphic-p) (my/compare-open) (funcall original)))

(advice-add 'diff-hl-ediff-current-hunk :around #'my/diff-hl-ediff)

(provide 'git-hunk)
;;; git-hunk.el ends here
