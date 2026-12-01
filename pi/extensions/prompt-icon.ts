import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Powerline (>) and pi-cc-tools (❯) style the prompt in the first input row.
const promptPrefix = /^ (?:\x1b\[[0-9;]*m)+[>❯](?=\x1b\[[0-9;]*m )/;
const promptIconGlyph = "\uF105"; // Nerd Fonts: nf-fa-angle_right

export default function promptIcon(pi: ExtensionAPI) {
	// Wrap the final editor after all session_start handlers have chosen their factories.
	pi.on("resources_discover", (_event, ctx) => {
		if (ctx.mode !== "tui") return;
		const previous = ctx.ui.getEditorComponent();
		if (!previous) return;

		ctx.ui.setEditorComponent((tui, theme, keybindings) => {
			const editor = previous(tui, theme, keybindings);
			const render = editor.render.bind(editor);
			editor.render = (width) => {
				const lines = render(width);
				const first = lines[1];
				if (!first || !promptPrefix.test(first)) return lines;
				const result = [...lines];
				const icon = editor.borderColor?.(promptIconGlyph) ?? theme.borderColor(promptIconGlyph);
				result[1] = first.replace(promptPrefix, ` ${icon}`);
				return result;
			};
			return editor;
		});
	});
}
