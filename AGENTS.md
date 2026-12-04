# Nagi agent instructions

Nagi is a personal iPhone video player and browser (Swift 6, iOS 17+).
Work on one observable task at a time; one agent edits the checkout at a time.

## Read first

- Read [handoff](docs/handoff.md) when starting or resuming work; verify it against Git and code.
- For product or UI changes, read [product rules](docs/product-rules.md) and [UX principles](docs/ux-principles.md).
- For implementation and verification, read [development](docs/development.md).
- Do not rely on another agent's chat history. Tools that do not auto-load this file must read it explicitly.

## Work within scope

- Inspect applicable instructions, Git status and relevant code/tests before editing. Preserve unrelated changes.
- Ask one focused question before investigating or implementing an ambiguous request; otherwise proceed autonomously.
- Preserve approved behavior. Do not redesign interactions under the guise of cleanup or platform conventions.
- UI and interaction work must start in the existing prototype, before app changes; follow the [prototype boundary](docs/ux-principles.md#prototype-boundary).
- The user's latest explicit decision takes precedence over project rules. Report code/document conflicts; do not treat a bug as the intended behavior.
- Keep changes minimal. Add dependencies, services or abstractions only for a current requirement; do not perform unrelated cleanup.
- Do not commit, push, install dependencies, change signing, reset app data or delete user media without explicit authorization. Commit and push are separate actions; split authorized commits by coherent feature or fix.
- App build/install permissions follow the delivery policy below; do not uninstall the app to resolve an installation problem.

## Deliver and hand off

- Follow the verification steps in [development](docs/development.md). Default for code changes: relevant automated tests, build, then install to the designated simulator.
- The user performs experience acceptance by default. Agent UI testing requires a task-specific request and uses **Nagi Online QA**. Real-device experience testing is the user's responsibility; real-device installation requires an explicit request.
- Review the final diff. Report changes, checks actually run, unverified behavior and remaining blockers. Tests, build, installation and user acceptance are separate outcomes.
- Update [handoff](docs/handoff.md) after a non-trivial task or when interrupted. State failures and pending work honestly.
- Keep rules concise and in English. Each rule has one canonical home; link instead of duplicating. Update affected rules and necessary tests in the same change as an approved behavior change. Keep README files user-facing.
- Documentation-only changes need link/content/diff checks, not app builds or installation.
