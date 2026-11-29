import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function rexHooks(pi: ExtensionAPI): void {
  let startupContext = "";

  pi.on("session_start", async (_event, ctx) => {
    // pi-subagents tags both append- and replace-mode prompts.
    if (/^<active_agent name=".*"\/>$/m.test(ctx.getSystemPrompt())) {
      startupContext = "";
      return;
    }

    const binDir = process.env.REX_BIN_DIR;
    const rex = binDir ? join(binDir, "rex") : "rex";
    const result = await pi.exec(rex, ["__internal", "session-start", "--agent", "pi"], {
      cwd: ctx.cwd,
      timeout: 5_000,
    });
    startupContext = result.code === 0 && !result.killed ? result.stdout.trim() : "";
  });

  pi.on("before_agent_start", (event) => {
    if (startupContext) {
      event.systemPromptOptions.sections.rex_session = startupContext +
        '\n\nWhen renaming this session, run `rex session rename -- "<label>($(bash -c "dirs +0"))"` from the session working directory. ' +
        'Use the task name alone for <label>. The directory is the full path with the home directory shown as ~ (e.g. ~/.pi/agent). ' +
        'Keep an existing name only if it matches the full label(directory) format for this task and directory.';
    }
  });
}
