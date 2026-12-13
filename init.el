;; -*- lexical-binding: t; -*-

(setq gc-cons-threshold (* 100 1024 1024))

(defun global/load-file-path ()
  "获取当前 load 的 file 的 path"
  (file-name-directory (file-truename load-file-name)))

;; load 插件 path
(defvar emacs-root-dir (concat (global/load-file-path) "lisp/"))

(defun add-subdirs-to-load-path (dir)
  "Recursive add directories to `load-path'."
  (let ((default-directory (file-name-as-directory dir)))
    (add-to-list 'load-path dir)
    (normal-top-level-add-subdirs-to-load-path)))
(add-subdirs-to-load-path emacs-root-dir)
;; Personal display configuration lives together; vendor paths stay unchanged.
(add-to-list 'load-path (expand-file-name "ui" emacs-root-dir))

;; Before anything binds a key: the shortcut reference lists the keys that
;; differ from Emacs's own, which it remembers as it loads.
(require 'init-keys)

;; The initial frame exists before this file loads.  Show the start page's
;; empty buffer during startup so *scratch* never flashes; file arguments
;; replace it as usual (see `my/workspace-startup').
(unless (or noninteractive (daemonp))
  (with-current-buffer (get-buffer-create "*Welcome*")
    (setq-local mode-line-format nil
                tab-line-exclude t
                cursor-type nil))
  (switch-to-buffer "*Welcome*")
  ;; Nor should the initial *scratch* linger as a tab.
  (set-window-prev-buffers nil nil))

;; State files under var/; must precede project.el.
(require 'init-session)

;; ibuffer
(global-set-key (kbd "C-x C-b") 'ibuffer)


(require 'global-shortkeys)
(require 'init-macos-input)
;; Editing defaults and completion are independent of the visual theme.
(setq-default indent-tabs-mode nil)
(fset 'yes-or-no-p 'y-or-n-p)

(require 'init-auto-save)

;; Frames, typography, tabs and sidebar.
(require 'frame-setting)
;; Minibuffer completion, shown in a floating panel.
(require 'init-completion)
(require 'init-palette-config)
(require 'init-tab-line)
(require 'init-sidebar)
(require 'edit-up)
(require 'init-fingertip)
(require 'init-treesit)
;; M-<up> and M-<down> grow and shrink the selection by syntax.
(require 'init-extend-selection)
(require 'init-markdown)
;; Rime is disabled by default; load init-emacs-rime manually to opt in.
;; Ink owns face styling; component configs own layout and interaction.
(add-to-list 'custom-theme-load-path (expand-file-name "ui" emacs-root-dir))
(load-theme 'ink t)
;; Windows as rounded cards on a gray canvas, after the theme it repaints.
(require 'init-islands)
(my/islands-mode 1)
;; One status bar in the echo area, under the cards; mode lines keep their edge.
(require 'init-status)
(my/status-mode 1)
(require 'init-jieba-word)
(require 'init-lsp)
;; Find and Problems tool windows along the frame's bottom.
(require 'init-find)
(require 'init-parameter-info)
(require 'init-multiple-carets)
(require 'init-sticky-lines)
(require 'init-search-config)
;; Submodules' files listed at once, for the search window's Files.
(require 'init-project-files)
;; Tool window lists, headers and buttons, styled as the sidebar.
(require 'init-tool-islands)
;; IntelliJ's Git tools on top of Magit: Commit tool window, change markers.
(require 'init-git)
(require 'init-hideshow)
(require 'init-navigation)
;; S-s-e lists the places visited and changed lately.
(require 'init-recent-locations)
;; Per-project workspaces and the start page shown without file arguments.
(require 'init-workspace)
(require 'init-welcome)

(require 'exec-path-from-shell)
;; .zprofile supplies tool paths; skip interactive shell plugins in .zshrc.
(setq exec-path-from-shell-arguments '("-l"))
(dolist (var '("AI_ISLANDS_TOKEN_REF" "SSH_AUTH_SOCK" "SSH_AGENT_PID" "GPG_AGENT_INFO" "LANG" "LC_CTYPE" "NIX_SSL_CERT_FILE" "NIX_PATH"))
  (add-to-list 'exec-path-from-shell-variables var))
(cond
 ((or (eq system-type 'darwin) (memq window-system '(mac ns x)))
  (exec-path-from-shell-initialize))
 ((and (daemonp) (not (getenv "AI_ISLANDS_TOKEN_REF")))
  (exec-path-from-shell-copy-env "AI_ISLANDS_TOKEN_REF")))
(require 'init-ai)
