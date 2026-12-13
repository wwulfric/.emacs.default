# AI Islands

Emacs commands for finding editor actions by description and drafting a commit
message from the Git index. The configuration in this repository registers both
integrations. The model backend loads on the first request.

## Using the commands

- Open the palette with `s-p`, type `?`, enter a description, and press
  Return. Choose a result and press Return to run the local command. In the
  Commands tab (`M-x`), `C-RET` uses the text you have already typed.
- In the Git Islands message buffer, click the AI bulb or press `C-c C-g`.
  Repeat to cancel. The draft uses the staged changes, your existing message,
  and recent commit subjects. Undo restores the previous text. If the draft,
  index or commit changed during generation, `C-c C-v` shows the suggestion.

## Model configuration

Install GNU ELPA's `llm` (0.31 or later) with `M-x package-install RET llm RET`.
The default provider uses OpenAI Responses. Set `OPENAI_API_KEY` in Emacs's
environment or store a password for machine `api.openai.com` in Emacs
`auth-source`. Set `ai-islands-openai-model` to choose a model explicitly.
Only triggering an action sends its input to the chosen service.

For a custom **Responses** endpoint, set the base URL and the model ID in
your Emacs init file. Include any path prefix, such as `/api/v1`; the adapter
appends `/responses`. Both Git and Palette use these defaults.

```elisp
(setq ai-islands-openai-base-url "https://gateway.example.com/api/v1"
      ai-islands-openai-model "your-model-id")
```

Use an `auth-source` entry for the gateway hostname (e.g. `machine
gateway.example.com login apikey password YOUR_GATEWAY_KEY`), or set
`AI_ISLANDS_API_KEY` in Emacs's environment for the custom service.
Changes apply to the next request.

To read your gateway token from 1Password when an action runs, copy the
token field's **Copy Secret Reference** in 1Password and set it in Emacs:

```elisp
(setq ai-islands-openai-token-reference "op://Personal/Emacs Gateway/token")
```

Each request runs `op read` asynchronously on the local machine. The reference
takes precedence over the environment and auth-source. Set it to `nil` to
restore the usual lookup. The running Emacs must find `op` in its executable
path and the CLI must have access to the field.

For example, to send only command searches to a local Chat Completions server:

```elisp
(with-eval-after-load 'ai-islands
  (defun my/local-command-model ()
    (require 'llm-openai)
    (make-llm-openai-compatible :url "http://localhost:8000/v1/"
                                :chat-model "your-model-name"))
  (setf (alist-get 'local ai-islands-profiles)
        '(:start ai-islands-llm-start :provider my/local-command-model)
        (alist-get 'palette-command-search ai-islands-task-profiles) 'local))
```

A backend's `:start` function receives the profile, instructions, input string,
output kind (`text` or `json`), and a completion function. It returns a
zero-argument cancel function. The public `ai-islands-generate` API delivers
one terminal result to `:on-finish`, including when the request is cancelled.
