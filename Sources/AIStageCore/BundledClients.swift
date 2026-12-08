// Default desktop-client selectors. Keep this JSON identical to orchestrator/config/clients.json.
// Do not load it with Bundle.module: that asserts when the resource bundle is missing from the .app.
enum BundledClients {
    static let json = #"""
{
  "clients": [
    {
      "id": "antigravity",
      "display_name": "Antigravity",
      "bundle_id": "com.google.GeminiMacOS",
      "app_path": "/Applications/Gemini.app",
      "enabled": true,
      "allow_send": false,
      "supports_workspace": true,
      "disabled_reason": "",
      "cost": 0.5,
      "speed": 0.6,
      "supports_vision": true,
      "skills": {
        "default": 0.74,
        "plan": 0.86,
        "feature": 0.8,
        "bugfix": 0.74,
        "review": 0.7,
        "vision": 0.92,
        "refactor": 0.75,
        "test": 0.66,
        "docs": 0.7
      },
      "new_chat": {
        "menu": ["File", "New Chat"],
        "buttons": ["New Conversation", "New Conversation in Project"],
        "title_contains": "New chat"
      },
      "input": {
        "role": "AXComboBox",
        "description": "Message input",
        "value_settable": true,
        "empty_unreliable": false
      },
      "send": {"labels": ["Send", "发送"], "fallback": "return"},
      "completion": {
        "kind": "antigravity_sqlite",
        "path": "~/.gemini/antigravity/conversation_summaries.db",
        "idle_buttons": ["Start Voice mode"],
        "labels": [],
        "heading": ""
      }
    },
    {
      "id": "codex",
      "display_name": "Codex",
      "bundle_id": "com.openai.codex",
      "app_path": "/Applications/ChatGPT.app",
      "enabled": true,
      "allow_send": false,
      "supports_workspace": true,
      "disabled_reason": "",
      "cost": 0.45,
      "speed": 0.7,
      "supports_vision": false,
      "skills": {
        "default": 0.8,
        "plan": 0.7,
        "feature": 0.86,
        "bugfix": 0.84,
        "review": 0.78,
        "refactor": 0.88,
        "test": 0.74,
        "docs": 0.55
      },
      "new_chat": {
        "menu": ["File", "New Chat"],
        "buttons": ["New local chat"],
        "title_contains": ""
      },
      "input": {
        "role": "AXTextArea",
        "descriptions": ["Do anything", "Work with ChatGPT"],
        "value_settable": true,
        "empty_unreliable": false
      },
      "send": {"labels": ["Send"], "fallback": "return"},
      "mode": {"popup_description": "Switch mode", "option": "Codex", "skip_when_contains": "current mode: Codex"},
      "completion": {
        "kind": "ax_buttons",
        "path": "",
        "idle_buttons": [],
        "labels": ["Copy", "Feedback", "Read aloud", "Share", "More actions"],
        "heading": "Latest response"
      }
    },
    {
      "id": "deepseek",
      "display_name": "DeepSeek",
      "bundle_id": "com.deepseek.dsh",
      "app_path": "/Applications/DeepSeek Harness.app",
      "enabled": true,
      "allow_send": false,
      "supports_workspace": true,
      "disabled_reason": "",
      "cost": 0.15,
      "speed": 0.85,
      "supports_vision": false,
      "skills": {
        "default": 0.72,
        "plan": 0.6,
        "feature": 0.74,
        "bugfix": 0.76,
        "review": 0.68,
        "refactor": 0.62,
        "test": 0.86,
        "docs": 0.88
      },
      "new_chat": {
        "menu": [],
        "buttons": ["New session"],
        "title_contains": ""
      },
      "input": {
        "role": "AXTextArea",
        "descriptions": ["Describe what you want to build", "Message or run a task"],
        "value_settable": true,
        "empty_unreliable": false
      },
      "send": {"labels": ["Send message"], "fallback": "return"},
      "completion": {
        "kind": "lock_gone",
        "path": "~/.dsh/sessions",
        "idle_buttons": [],
        "labels": [],
        "heading": ""
      }
    },
    {
      "id": "minimax",
      "display_name": "MiniMax Code",
      "bundle_id": "com.minimax.agent.cn",
      "app_path": "/Applications/MiniMax Code.app",
      "enabled": true,
      "allow_send": false,
      "supports_workspace": true,
      "disabled_reason": "",
      "cost": 0.22,
      "speed": 0.55,
      "supports_vision": true,
      "skills": {
        "default": 0.7,
        "plan": 0.62,
        "feature": 0.74,
        "bugfix": 0.68,
        "review": 0.62,
        "docs": 0.9,
        "test": 0.7
      },
      "new_chat": {
        "menu": [],
        "buttons": ["新建任务", "新建无项目任务", "新建项目"],
        "title_contains": ""
      },
      "input": {
        "role": "AXTextArea",
        "description": "输入消息",
        "value_settable": false,
        "empty_unreliable": true
      },
      "send": {"labels": ["发送消息"], "fallback": "return"},
      "completion": {
        "kind": "minimax_sqlite",
        "path": "~/.minimax/v2/sqlite/runtime-state.sqlite",
        "idle_buttons": [],
        "labels": [],
        "heading": ""
      }
    },
    {
      "id": "claude",
      "display_name": "Claude",
      "bundle_id": "com.anthropic.claudefordesktop",
      "app_path": "/Applications/Claude.app",
      "enabled": false,
      "allow_send": false,
      "supports_workspace": false,
      "disabled_reason": "账号目前是 Organization disabled，已从路由里排除",
      "cost": 0.7,
      "speed": 0.55,
      "supports_vision": true,
      "skills": {
        "default": 0.84,
        "plan": 0.8,
        "feature": 0.88,
        "review": 0.93,
        "refactor": 0.93
      },
      "new_chat": {
        "menu": ["File", "New Chat"],
        "buttons": [],
        "title_contains": ""
      },
      "input": {
        "role": "AXTextArea",
        "description": "Message",
        "value_settable": true,
        "empty_unreliable": false
      },
      "send": {"labels": ["Send"], "fallback": "return"},
      "completion": {
        "kind": "ax_buttons",
        "path": "",
        "idle_buttons": [],
        "labels": ["Copy"],
        "heading": ""
      }
    }
  ]
}
"""#
}
