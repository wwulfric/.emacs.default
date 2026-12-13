;;; init-markdown.el --- Markdown reading and editing -*- lexical-binding: t; -*-

(defun my/markdown-setup ()
  "Use prose typography and reveal Markdown source at point."
  ;; Documentation popups use hidden Markdown buffers.
  (unless (string-prefix-p " " (buffer-name))
    (variable-pitch-mode 1)
    (visual-line-mode 1)
    (setq-local line-spacing 0.12
                word-wrap-by-category t)
    (unless (buffer-base-buffer)
      (require 'expui-icons)
      (require 'markdown-ts-appear)
      (setq-local markdown-ts-appear-link-icon (expui-icons-icon "ide/externalLink")
                  markdown-ts-appear-wikilink-icon (expui-icons-icon "actions/addLink")
                  markdown-ts-appear-image-icon (expui-icons-icon "image"))
      (markdown-ts-appear-mode 1))))

(add-hook 'markdown-ts-mode-hook #'my/markdown-setup)

(provide 'init-markdown)
;;; init-markdown.el ends here
