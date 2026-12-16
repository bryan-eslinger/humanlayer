import type { SlashCommand } from '../components/slash-command-list'
import type { SessionLabel } from '../components/session-label-badge'
import { RPI_SKILLS } from './rpi-skill-metadata'

export { RPI_SKILLS, type RpiSkill } from './rpi-skill-metadata'
import type { RpiSkill } from './rpi-skill-metadata'

const RPI_SKILL_ALIASES = [
	{
		name: 'rpi:create-worktree',
		insertText: '/rpi:setup-worktree',
	},
	{
		name: 'rpi:configure-workspace',
		insertText: '/rpi:configure-workspaces',
	},
	{
		name: 'rpi:create-research-plan',
		insertText: '/rpi:create-research-questions',
	},
	{
		name: 'rpi:create-outline',
		insertText: '/rpi:create-structure-outline',
	},
	{
		name: 'rpi:iterate-outline',
		insertText: '/rpi:iterate-structure-outline',
	},
] as const

/**
 * Slash commands derived from RPI skills for use with RichTextEditor
 * Names include leading slash so they display and send correctly (e.g., '/rpi:create-plan')
 * Aliases are defined separately so workflow metadata stays canonical-only.
 */
export const RPI_SLASH_COMMANDS: SlashCommand[] = [
	...RPI_SKILLS.map((skill) => ({
		name: `/${skill.name}`,
		source: 'bundled' as const,
	})),
	...RPI_SKILL_ALIASES.map((alias) => ({
		name: `/${alias.name}`,
		source: 'bundled' as const,
		insertText: alias.insertText,
	})),
]

/**
 * Session labels derived from RPI skills, deduplicated since multiple skills can
 * share the same label.
 *
 * The array index encodes progression rank (ascending = more progressed), so the
 * order here is load-bearing: both the sidebar (`getMostProgressedLabel`) and the
 * task table (`useTaskMostProgressedLabel`) pick the "furthest along" label by
 * `RPI_LABELS.findIndex(name)`. The order is the order each label first appears in
 * RPI_SKILLS (which is maintained in progression order), with `rpi:todo` prepended
 * so it ranks lowest since it has no corresponding skill.
 * Locked in by the rank-contract test in `rpi-skills.test.ts`.
 */
export const RPI_LABELS: SessionLabel[] = RPI_SKILLS.reduce(
	(acc, skill) => {
		if (!acc.some((label) => label.name === skill.label.name)) {
			acc.push(skill.label)
		}
		return acc
	},
	[{ name: 'rpi:todo', title: 'todo' }] as SessionLabel[],
)

/**
 * Button labels for next step prompts, keyed by skill ID
 */
export const NEXT_STEP_BUTTON_LABELS: Record<string, string> = Object.fromEntries(
	RPI_SKILLS.map((skill) => [skill.skillId, skill.buttonText]),
)

/**
 * Map from phase label name (e.g. 'rpi:plan') to the "create" slash command for that phase.
 * Used when clicking unstarted phase placeholders in the workflow graph.
 */
export const PHASE_LABEL_TO_SLASH_COMMAND: Record<string, string> = Object.fromEntries(
	RPI_LABELS.filter((l) => l.name !== 'rpi:todo')
		.map((label) => {
			const skill = RPI_SKILLS.find((s) => s.label.name === label.name)
			return skill ? [label.name, `/${skill.name}`] : null
		})
		.filter(Boolean) as [string, string][],
)

/**
 * Map from phase label name (e.g. 'rpi:plan') to the "iterate" slash command for that phase.
 * Used by the "Continue in New Session" button to navigate to the draft launcher with the iterate skill.
 */
export const PHASE_LABEL_TO_ITERATE_SLASH_COMMAND: Record<string, string> = Object.fromEntries(
	RPI_LABELS.filter((l) => l.name !== 'rpi:todo')
		.map((label) => {
			const skill = RPI_SKILLS.find((s) => s.label.name === label.name && s.skillId.startsWith('iterate-'))
			return skill ? [label.name, `/${skill.name}`] : null
		})
		.filter(Boolean) as [string, string][],
)

/**
 * Map from skill ID (e.g. 'create-plan') to slash command (e.g. '/rpi:create-plan').
 * Used by next step buttons to derive the slash command from nextStepType.
 */
export const SKILL_ID_TO_SLASH_COMMAND: Record<string, string> = Object.fromEntries(
	RPI_SKILLS.map((skill) => [skill.skillId, `/${skill.name}`]),
)

/**
 * Lookup map from full skill name (e.g. "rpi:create-research") to RpiSkill
 * Used by ConversationEventRow to resolve skill color at render time
 */
export const RPI_SKILL_BY_NAME = new Map<string, RpiSkill>(RPI_SKILLS.map((s) => [s.name, s]))

/**
 * Maps RPI session label names to their corresponding auto-advance flag column names
 * on the tasks table. Used by notification suppression and button state logic.
 * Labels not in this map (e.g. 'rpi:design', 'rpi:structure') have no auto-advance toggle.
 */
export const LABEL_TO_AUTO_ADVANCE_FIELD = {
	'rpi:research-questions': 'auto_advance_questions_to_research',
	'rpi:research': 'auto_advance_research_to_design',
	'rpi:plan': 'auto_advance_plan_to_worktree',
	'rpi:worktree-setup': 'auto_advance_worktree_to_implementation',
	'rpi:implementation': 'auto_advance_implementation_to_pr',
} as const
