# Keydish product notes

## Who to try this with first

Mac developers who switch between coding agents and already have trusted command-line tools. The first question for a beta tester is whether they can give a tool access for one specific job without creating another project secrets file.

A concrete demo is a disposable development token for a trusted status command. Bind it to one executable and project, choose **One run**, and ask two agents to run the same check. Both can preview the rule. Only the first eligible launch receives the value. Show the spent grant and how to authorize another run.

## Similar products

- [1Password CLI](https://www.1password.dev/cli/reference/commands/run) injects credentials into a subprocess and masks output. [1Password for Agents](https://support.1password.com/1password-for-agents/) separately handles approved browser logins with supported agents.
- [Infisical Agent Vault](https://infisical.com/docs/documentation/platform/agent-vault/overview) manages sessions and brokers access to services including APIs, databases and SSH. Its [open source project](https://github.com/Infisical/agent-vault) uses a network proxy. Keydish passes a credential directly to a local program.
- [CredValet](https://karanlabs.com/credvalet/) offers local Mac approvals, request rules and activity history. It can attach credentials to network requests through a proxy.
- [AgentSecrets](https://github.com/dev-foundations/agent-secrets) uses native credential stores and a CLI for coding agents. Its local command execution model is particularly close to this project's.

These comparisons come from each product's published documentation. They do not establish market demand or an independent security assessment.

## What to test

The proposed advantage is a short path from adding a secret to approving one local job. All controls live in a native Mac window. No account or proxy setup is required. A user should be able to predict the outcome of the next command, distinguish use from replacement or deletion, and understand that the receiving process gets the secret.

Test the remembered-command flow in the actual target agents. The parent process and 15-minute limit narrow repeats. An agent that creates a new shell on each call will need fresh approval. Ask testers to find, interpret and end a remembered approval without looking up the instructions.

Before public distribution, complete the [release checks](docs/RELEASE.md), the [owner checks](docs/OWNER-CHECK.md) and an independent security review. Test recovery on Macs with and without Touch ID. Evaluate whether users need authenticated agent identity or service-specific operations that keep secrets inside a broker.
