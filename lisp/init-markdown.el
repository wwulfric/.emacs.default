;;; init-markdown.el --- Markdown reading and editing -*- lexical-binding: t; -*-

(defvar markdown-ts-mode-map)
(defvar markdown-ts-prose-mode)
(defvar markdown-ts-prose-mode-map)
(declare-function markdown-ts-prose-edit-link "markdown-ts-prose")

(autoload 'markdown-ts-prose-mode "markdown-ts-prose" nil t)

(defun my/markdown-setup ()
  "Leave hidden documentation popups and embedded code buffers alone."
  (when (and (eq major-mode 'markdown-ts-mode)
             (not (string-prefix-p " " (buffer-name)))
             (not (buffer-base-buffer))
             (not (bound-and-true-p git-islands-diff-temporary-buffer))
             (treesit-parser-list nil 'markdown))
    (markdown-ts-prose-mode 1)))

(add-hook 'markdown-ts-mode-hook #'my/markdown-setup)

(defvar-local my/markdown-resume-after-diff nil)

(defun my/markdown-diff-layout ()
  "Let Diff own its gutters while borrowing a Markdown editor."
  (cond
   ((bound-and-true-p git-islands-diff-mode)
    (when (bound-and-true-p markdown-ts-prose-mode)
      (setq my/markdown-resume-after-diff t)
      (markdown-ts-prose-mode -1)))
   (my/markdown-resume-after-diff
    (setq my/markdown-resume-after-diff nil)
    (markdown-ts-prose-mode 1))))

(add-hook 'git-islands-diff-mode-hook #'my/markdown-diff-layout)

(defun my/markdown-keep-scroll-point ()
  "Keep the visible position chosen by pixel scrolling after hidden markup."
  ;; At a soft wrap, Emacs can move point back onto the invisible opening
  ;; delimiter after the scroll command.  Redisplay then recenters the
  ;; window.  Emacs resets this flag before reading the next command.
  (when (and (eq this-command 'pixel-scroll-precision)
             (not (bobp))
             (invisible-p (1- (point)))
             (not (invisible-p (point))))
    (setq disable-point-adjustment t)))

(defun my/markdown-scroll-setup ()
  "Limit the point adjustment workaround to rendered Markdown."
  (if markdown-ts-prose-mode
      (add-hook 'post-command-hook #'my/markdown-keep-scroll-point 85 t)
    (remove-hook 'post-command-hook #'my/markdown-keep-scroll-point t)))

(add-hook 'markdown-ts-prose-mode-hook #'my/markdown-scroll-setup)

(with-eval-after-load 'markdown-ts-mode
  (keymap-set markdown-ts-mode-map "C-c C-x m" #'markdown-ts-prose-mode))

(with-eval-after-load 'markdown-ts-prose
  (keymap-set markdown-ts-prose-mode-map "C-c C-l" #'markdown-ts-prose-edit-link))

(provide 'init-markdown)
;;; init-markdown.el ends here
