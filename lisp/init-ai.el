;;; init-ai.el --- Model-assisted actions in the editor -*- lexical-binding: t; -*-

;;; Code:
(require 'palette-islands-search)

(setq llm-warn-on-nonfree nil)

(setq ai-islands-openai-base-url "https://api.openai.com/v1"
      ai-islands-openai-model "gpt-6.2-sol"
      ai-islands-openai-reasoning-effort "medium"
      ai-islands-openai-token-reference (getenv "AI_ISLANDS_TOKEN_REF"))

;; Optional machine-specific overrides.
(load (expand-file-name "var/ai-islands-config.el" user-emacs-directory) t t)

(autoload 'ai-islands-palette-search "ai-islands-palette" nil t)
(autoload 'ai-islands-palette-switch-from-commands "ai-islands-palette" nil t)
(autoload 'ai-islands-git-generate "ai-islands-git" nil t)
(autoload 'ai-islands-git-show-suggestion "ai-islands-git" nil t)
(add-to-list 'palette-islands-search-kinds '(ask "?" "Ask" ai-islands-palette-search) t)

(defun my/ai-palette-configured-commands ()
  "Include the personal bindings listed in the keymap reference."
  (when (fboundp 'my/keys--changed)
    (mapcar #'cdr (my/keys--changed 'global-map nil))))

(with-eval-after-load 'ai-islands-palette
  (setq ai-islands-palette-preferred-commands-function
        #'my/ai-palette-configured-commands))

(defun my/ai-command-search-shortcut ()
  "Offer the current Commands query to the natural-language search."
  (when (eq palette-islands-search--current 'commands)
    (let ((map (make-sparse-keymap)))
      (keymap-set map "C-<return>" #'ai-islands-palette-switch-from-commands)
      (use-local-map (make-composed-keymap map (current-local-map))))
    (palette-islands-set-action "C-RET" "Ask AI")))

(add-hook 'minibuffer-setup-hook #'my/ai-command-search-shortcut 99)

(defun my/ai-commit-icon ()
  "Return the commit action's icon for the current message buffer."
  (if (bound-and-true-p ai-islands-git--job) "progress/stop" "actions/aiIntentionBulb"))

(defun my/ai-commit-help ()
  "Describe the commit action available in the current message buffer."
  (if (bound-and-true-p ai-islands-git--job)
      "Stop generating (C-c C-g)"
    "Generate Commit Message (C-c C-g)"))

(with-eval-after-load 'git-islands-commit-panel
  (add-to-list 'git-islands-message-extra-actions
               '(my/ai-commit-icon ai-islands-git-generate my/ai-commit-help) t)
  (keymap-set git-islands-message-mode-map "C-c C-g" #'ai-islands-git-generate)
  (keymap-set git-islands-message-mode-map "C-c C-v" #'ai-islands-git-show-suggestion))

(provide 'init-ai)
;;; init-ai.el ends here
