# Microsoft Foundry

Set `foundry_base_url` to run Claude Code against Claude models deployed in Microsoft Foundry instead of Amazon Bedrock. Claude Code then runs in its own Microsoft Foundry mode, and the key saved in the Bedrock key field is a Foundry API key.

| Without Foundry                                        | With `foundry_base_url`                                |
| ------------------------------------------------------ | ------------------------------------------------------ |
| A Bedrock key is an Amazon Bedrock API key             | The same field holds a Foundry API key, at every scope |
| Claude Code, OpenCode, and Codex call AWS with the key | Claude Code calls the Foundry endpoint with the key    |
| OpenCode and Codex are available with a key            | OpenCode and Codex are unavailable with a key          |
| Model selections are Bedrock model IDs                 | Model selections are sent as Foundry deployment names  |
| IAM mode calls Amazon Bedrock with the inference role  | Unchanged: IAM mode does not use Foundry               |
| Kiro uses its own API key                              | Unchanged                                              |

The setting follows the same contract as the [Bedrock gateway](bedrock-gateway.md): the credential broker leases a key in the Bedrock slot as Foundry key material that names the endpoint, and a runtime refuses the key unless its own `FOUNDRY_BASE_URL` names the same endpoint. The key reaches only Claude Code, under `ANTHROPIC_FOUNDRY_API_KEY`; no Bedrock variable is set for that run, so the key cannot be sent to AWS. A deployment sets either `bedrock_gateway_url` or `foundry_base_url`, never both.

## Before you start

**Authentication mode.** Foundry is used in **Keys** mode only. In [IAM mode](bedrock-iam.md) the setting has no effect.

**Azure subscription.** Claude models in Foundry are sold through Azure Marketplace, so the Foundry resource needs a subscription that can buy them: Microsoft documents an Enterprise Agreement (EA) or Microsoft Customer Agreement for enterprise (MCA-E) subscription. Free trial, student, Visual Studio credit and other credit-only subscriptions cannot deploy Claude models. The Foundry resource can live in a different subscription, tenant or cloud from the platform; the platform needs only its endpoint and an API key.

**In the Microsoft Foundry portal:**

1. Create or pick a Foundry resource in a region that offers Claude models. Note the resource name.
2. Deploy the Claude models your workflows use, one deployment per model. Name each deployment after its model ID, such as `claude-sonnet-4-6`, and pin a model version rather than auto-update.
3. Choose each deployment's hosting option deliberately: it decides whether inference runs on Azure or on Anthropic infrastructure, which may matter for your data-residency terms.
4. Copy an API key from **Endpoints and keys**.

The endpoint is `https://<resource>.services.ai.azure.com/anthropic`.

**Network.** Only the agent runtime calls Foundry, over the internet through the deployment's NAT gateways. If you turned on [agent sandboxing](agent-sandboxing.md), allow the resource host, `<resource>.services.ai.azure.com`; **Admin → Agents → Agent sandboxing** lists it under _Claude Code with Microsoft Foundry_.

## Set it up

1. **On a deployment that is in use**, finish or cancel started intents first. `deploy-terraform.sh` refuses to set, change or remove `foundry_base_url` while intents are started, running or parked, because a runtime session keeps the endpoint it started with.
2. Add the endpoint and, if your deployments are not named after their model IDs, the deployment names to the environment's `.tfvars` file:

   ```hcl
   foundry_base_url = "https://contoso-ai.services.ai.azure.com/anthropic"

   foundry_model_deployments = {
     opus   = "claude-opus-4-6"
     sonnet = "claude-sonnet-4-6"
     haiku  = "claude-haiku-4-5"
   }
   ```

3. Deploy as usual.
4. In **Admin → Agents → Platform Agent Credentials**, the first field now reads **Microsoft Foundry API Key**. Paste the key and save. Spaces and members can save their own Foundry keys the same way.
5. Start an intent with Claude Code to confirm the setup. OpenCode and Codex show as _not supported with Microsoft Foundry_ in the agent pickers.

## Model names

On a run that uses a Foundry key, `--model` names a Foundry deployment. Runs in IAM mode on the same deployment call Amazon Bedrock and keep Bedrock model IDs. For Foundry runs, the runtime resolves the configured model chain as follows:

- `opus`, `sonnet` and `haiku` resolve to `foundry_model_deployments`, or to `claude-opus-4-6`, `claude-sonnet-4-6` and `claude-haiku-4-5` when unset. All three are also pinned in Claude Code (`ANTHROPIC_DEFAULT_*_MODEL`) for its subagents and background calls.
- A saved Bedrock model ID, such as `us.anthropic.claude-sonnet-4-6` or `anthropic.claude-opus-4-6-v1`, resolves to the deployment named after the same model, here `claude-sonnet-4-6` and `claude-opus-4-6`. Model pickers on a deployment hosted on AWS still list Bedrock models; this keeps their selections usable.
- Any other value is used as a deployment name.

Token prices for cost tracking come from the AWS Price List and do not cover Foundry deployment names, so runs on Foundry record usage without a cost.

## Remove it

Finish or cancel started intents, remove `foundry_base_url` and `foundry_model_deployments` from the `.tfvars` file, deploy, and replace every saved Foundry key with an Amazon Bedrock API key: the runtime refuses a key whose lease names an endpoint it is not configured for.
