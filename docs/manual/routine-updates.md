# Routine package updates

In **Manager → Advanced → Authority**, set **Scope** to **All projects**. Under **Updates**, choose **Notify** for a message after each verified routine update or **Autonomous** to keep successes quiet. Select **Apply change**.

If you already chose either level before automatic updates were available, choose **Review automatic maintenance…** to opt in. If the Studio state or update support changes during review, the confirmation closes. Check the current setting before trying again.

Both settings let Alfred install eligible updates on the Studio while Manager is active and sessions and jobs are idle. The default is **Ask**. **Forbidden** blocks Manager updates.

For a manual update, check the exact list in **Review updates**. If the selection or Studio state changes, **Run on Studio** becomes unavailable. Cancel and open a fresh review. The same rule applies to **Confirm** when reviewing Alfred’s proposed actions.

Alfred checks one visible suggestion at a time. Dismiss, snooze or mute the suggestion to keep it out of automatic updates. A change to the policy or a pause stops an update that is still being checked. An installer that has already started can finish.

Alfred checks again after the package manager reports the available version. If the Studio is now busy, a project needs urgent attention, or the health or suggestion checks are incomplete, Alfred skips the installation. You can see the skip in **Activity**.

## What qualifies

Only an installed tool in this list can receive a routine update.

| Installation | Tools |
| --- | --- |
| Global npm or pnpm | prettier, eslint, stylelint, markdownlint-cli, typescript |
| Python user packages installed with pip | black, isort, flake8, mypy, pylint, yamllint, autopep8 |

Both versions must have three numbers. The target must be newer, with the same first number, and that number must be at least one. For example, 3.9.9 to 3.10.0 qualifies. Previews, 0.x releases and jumps to a new major version need review.

Alfred requests the exact target. For npm and pnpm he asks the installer to skip package scripts. For pip he requires prebuilt wheels and skips editable installations. Dependencies can still change, and the installer can fail if it needs a script or a source build.

Homebrew upgrades have no exact version pin in Octopod. Review them yourself in [Suggestions](suggestions.md). macOS, agents, package managers and runtimes stay outside routine updates. Major upgrades, Docker Desktop, macOS and incompatible agent versions need your attention.

## When a result needs attention

Check **Activity** for the package, version change and outcome. Success means the package manager reports the requested version as installed. It does not test the tool or your projects.

A failed installer, missing version evidence or interrupted update leaves a hold. Check the actual version on the Studio and whether an installer is still running. Once you understand the result, use **Clear the hold without retrying** in Manager or confirm `/checkedupdate` in Telegram. Clearing the hold runs no installer.
