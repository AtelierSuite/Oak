# Oak

Agentic web browser for iPhone, iPad and Mac that browses for you, hands control back for passkeys and CAPTCHAs, and runs your own skills.

## Choosing a model

In Settings, select Apple Private Cloud Compute, Claude, or OpenAI. Oak uses only the selected provider for each task. Private Cloud Compute is the default and requires a supported device and an entitled build.

For OpenAI, save an API key and choose a model that supports the Responses API, function calling, and image input. Oak defaults to GPT-6 Luna (`gpt-6-luna`) for OpenAI. You can enter a different model ID. **Test connection** sends a short request to the selected API and may incur usage charges. Claude and OpenAI keys are stored separately in the device Keychain.

Oak sends task prompts and relevant page data, including requested screenshots, to the selected provider. OpenAI requests set `store` to `false` and replay the task history from Oak.

## Finding controls

The agent can use `find` to locate controls and headings by text, accessible name, or role anywhere on the page. It returns up to 10 matches by default, including off-screen references. Private Cloud Compute starts with a viewport snapshot and can request a full snapshot when it needs more context.

Use `extract` to collect table rows, lists of products, or links as structured data. It returns up to 20 rows by default. The agent can request subsequent rows using the returned offset, or use a container reference to select a particular table or list.
