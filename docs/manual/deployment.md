# Deploy with GitHub Actions

In **Supervisor → Manager → Advanced → Deploy**, you can enroll one GitHub repository and one **staging** or **production** environment. Manager never infers a deployment from a finished assignment. You confirm each workflow run. Running a workflow can interrupt service and incur costs outside the Supervisor budget.

The Studio checks the response from the health endpoint before allowing a deployment. A redirect or a response larger than 1 MiB fails the check. If the check fails, verify that the configured host serves the health response directly.

## Before you start

- Use two trusted GitHub Actions workflows in a published immutable release with a lightweight tag. One deploys, the other restores an earlier revision. Both must follow the [workflow and health contract](../technical/deployment.md#workflow-and-health-contract). Review the files at the release commit and verify the environment protections in GitHub.
- The site must report its current revision and health over HTTPS. Manager starts with a healthy site. It cannot bootstrap a first deployment.
- Provision a separate GitHub credential for this repository on the Studio. In Keychain Access, create a local generic password in the login keychain. Use `app.missioncontrol.deployment` as the item name and the exact `owner/repository` as the account. Limit the fine-grained credential to that repository with [Actions write](https://docs.github.com/en/rest/actions/workflows#create-a-workflow-dispatch-event) and [Contents read](https://docs.github.com/en/rest/git/commits#get-a-commit). The Studio host must be able to read it without a prompt. Keep it out of chat and the Deploy form.

## Enroll and deploy

1. Enable or resume Manager. In **Deploy**, enter the repository with GitHub’s exact capitalization, the environment, the workflow release tag, two distinct workflow filenames and the health hostname. Use a hostname alone, without a scheme, port or path.
2. Choose **Inspect…** and review the GitHub target and health address. **Confirm** lets the Studio inspect them. Compare the repository, environment, workflow commit, file hashes and healthy revision with your intended target. Choose **Enroll…** and confirm the pair.
3. Enter the full 40-character lowercase commit hash of the application in **Commit to deploy**. The workflow release tag stays fixed. Choose **Deploy…**. Check the current release, intended commit and recovery revision, then **Confirm**. Hashes appear in two groups of 20 for readability.
4. **Waiting for GitHub** means GitHub accepted the dispatch. Handle required environment approvals in GitHub. Manager checks the run roughly once a minute while active. **Refresh…** checks the evidence without starting another run. **Succeeded** requires both a successful matching run and a healthy site on the exact requested revision.

**Failed** means the workflow or its health check failed. Check the live site and run. If a different revision went live, **Recover…** offers the previous known healthy revision. Check the target again and confirm that separate action. **Authority** can forbid **Deploy** and **Recover** separately. Both still require confirmation at other levels.

**Uncertain** means Manager cannot prove the result. An **Unverified site observation** can show what the site reports while GitHub evidence is missing. Inspect the site and the GitHub run named for the operation. Use **Refresh…** again after the evidence becomes available. Regular checks stop after 30 minutes. An active Manager also checks unresolved runs when the Studio host restarts. Manager blocks new runs and **Forget…** while the result remains unresolved. It never repeats a dispatch automatically. A missing or ambiguous GitHub record can leave the target blocked.

If the Studio host quits during inspection or the checks before enrollment, deployment or recovery, Alfred stops before the next check or action. A workflow already sent to GitHub can still finish. If Alfred finds the GitHub run during shutdown, he keeps its ID and waits until restart to check the site. A site check already underway can still finish and save its result without a new Telegram notice. After restart, check **Deploy** and use **Refresh…** for any unresolved run.

To change targets, choose **Forget…** after any outstanding run is resolved. This removes the enrollment. Remove or rotate the Studio credential separately. If the repository, workflow, environment or live revision changed before dispatch, inspect and enroll again.

## In the paired Telegram chat

Use `/deployment` for current status. Use `/inspectdeploy owner/repository staging tag deploy.yml recover.yml staging.example.org` with your own target, then `/enrolldeploy`. For `/deploy`, split the full commit hash into two groups of 20 separated by one space. Use `/deploycheck`, `/recover` or `/forgetdeploy` for the other controls. Review the one-use confirmation each time.
