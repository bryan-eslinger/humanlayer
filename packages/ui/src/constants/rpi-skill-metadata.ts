export interface RpiSkill {
	name: string
	skillId: string
	label: { name: string; title: string }
	buttonText: string
}

// Progression rank depends on first appearance of each label in this list.
export const RPI_SKILLS: readonly RpiSkill[] = [
	{ name: 'rpi:create-research-questions', skillId: 'create-research-questions', label: { name: 'rpi:research-questions', title: 'research-questions' }, buttonText: 'proceed to research questions' },
	{ name: 'rpi:iterate-research-questions', skillId: 'iterate-research-questions', label: { name: 'rpi:research-questions', title: 'research-questions' }, buttonText: 'iterate research questions' },
	{ name: 'rpi:create-research', skillId: 'create-research', label: { name: 'rpi:research', title: 'research' }, buttonText: 'proceed to research' },
	{ name: 'rpi:iterate-research', skillId: 'iterate-research', label: { name: 'rpi:research', title: 'research' }, buttonText: 'iterate research' },
	{ name: 'rpi:create-design-discussion', skillId: 'create-design-discussion', label: { name: 'rpi:design', title: 'design' }, buttonText: 'proceed to design' },
	{ name: 'rpi:iterate-design-discussion', skillId: 'iterate-design-discussion', label: { name: 'rpi:design', title: 'design' }, buttonText: 'iterate design' },
	{ name: 'rpi:create-prd', skillId: 'create-prd', label: { name: 'rpi:design-prd', title: 'design-prd' }, buttonText: 'proceed to PRD' },
	{ name: 'rpi:iterate-prd', skillId: 'iterate-prd', label: { name: 'rpi:design-prd', title: 'design-prd' }, buttonText: 'iterate PRD' },
	{ name: 'rpi:create-tdd', skillId: 'create-tdd', label: { name: 'rpi:design-tdd', title: 'design-tdd' }, buttonText: 'proceed to TDD' },
	{ name: 'rpi:iterate-tdd', skillId: 'iterate-tdd', label: { name: 'rpi:design-tdd', title: 'design-tdd' }, buttonText: 'iterate TDD' },
	{ name: 'rpi:create-structure-outline', skillId: 'create-structure-outline', label: { name: 'rpi:structure', title: 'structure' }, buttonText: 'proceed to outline' },
	{ name: 'rpi:iterate-structure-outline', skillId: 'iterate-structure-outline', label: { name: 'rpi:structure', title: 'structure' }, buttonText: 'iterate outline' },
	{ name: 'rpi:create-plan', skillId: 'create-plan', label: { name: 'rpi:plan', title: 'plan' }, buttonText: 'write plan' },
	{ name: 'rpi:iterate-plan', skillId: 'iterate-plan', label: { name: 'rpi:plan', title: 'plan' }, buttonText: 'iterate plan' },
	{ name: 'rpi:configure-workspaces', skillId: 'configure-workspaces', label: { name: 'rpi:worktree-setup', title: 'worktree-setup' }, buttonText: 'configure workspaces' },
	{ name: 'rpi:setup-worktree', skillId: 'setup-worktree', label: { name: 'rpi:worktree-setup', title: 'worktree-setup' }, buttonText: 'setup worktree' },
	{ name: 'rpi:implement-plan', skillId: 'implement-plan', label: { name: 'rpi:implementation', title: 'implementation' }, buttonText: 'implement' },
	{ name: 'rpi:implement-outline', skillId: 'implement-outline', label: { name: 'rpi:implementation', title: 'implementation' }, buttonText: 'implement from outline' },
	{ name: 'rpi:iterate-implementation', skillId: 'iterate-implementation', label: { name: 'rpi:implementation', title: 'implementation' }, buttonText: 'iterate implementation' },
	{ name: 'rpi:describe-pr', skillId: 'describe-pr', label: { name: 'rpi:describe-pr', title: 'describe-pr' }, buttonText: 'create pull request' },
	{ name: 'rpi:ci-commit', skillId: 'ci-commit', label: { name: 'rpi:implementation', title: 'implementation' }, buttonText: 'commit changes' },
	{ name: 'rpi:review-artifact-comments', skillId: 'review-artifact-comments', label: { name: 'rpi:review', title: 'review' }, buttonText: 'review comments' },
]
