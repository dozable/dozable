# admin — instructions

**What it is for.** A shipped workspace template, "Admin", first in the gallery: one Claude Code agent with your full
access, for admin work across this Mac. It runs **unfenced and acts as you** — your files, your Keychain and your
network, with no fence, no proxy and no placeholders. You talk to it in the room. When the work fits in one folder,
`solo` (fenced) is the safer choice.

**How to use it.**

- Make one: `doz workspace new [NAME] --template admin --yes` (or the dashboard's New workspace gallery, where the tick
  "Yes, admin acts as me" is never preselected). doz fills the placeholders and writes `NAME.workspace.yaml` and
  `DESCRIPTION.md` into `~/doz-workspaces/NAME/`, then plans and sets it up. `--dry-run` shows the plan and writes nothing.
- Every later `doz workspace up` asks again: an unfenced agent is confirmed at every up, never by inheritance.
- Look at what doz carries: `doz workspace templates admin --files`.

**Placeholders.** `{{space}}` (the workspace's name), `{{owner}}` (you, as chat knows you), `{{folder}}` (the work
folder) and `{{who}}` (the name's chat-safe prefix, so two workspaces from one template never share an agent's name).
Each value is written JSON-quoted.

**Files.** `admin.workspace.yaml` (the model: its agent writes `where: desk` itself, and the place `desk` is
`isolation: unfenced`; no network, since nothing enforces one for an unfenced agent), `template.json` (what the
gallery reads; the agent's `where` is `unfenced`), `DESCRIPTION.md` (posted in the room when it starts). These three
are GENERATED into `Sources/DozableKit/Resources/templates/admin/` by `make templates` — edit them here, never there.

**Rules every template keeps.** Only this template runs an agent unfenced, and it is confirmed at every up; a manager is
always one of your bots (`external: { bot: … }`), never owned.
