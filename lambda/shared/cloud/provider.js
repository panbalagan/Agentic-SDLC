// Cloud provider selection for the adapter seam in this folder.
//
// CLOUD_PROVIDER names the cloud a deployment runs on: `aws` (the default, every existing
// deployment) or `azure`. Code that reaches object storage or secrets through the adapters
// here works on either; the composition root of each function builds the provider's SDK
// client and passes it to the matching `create*` factory, so shared code imports no cloud SDK
// it does not need and the AWS bundles carry no Azure dependency.

export const CLOUD_PROVIDERS = Object.freeze(['aws', 'azure']);

// An unknown value throws instead of falling back to AWS: a deployment that asked for Azure and
// silently talked to AWS endpoints would fail later and further from the cause.
export const cloudProvider = (env = process.env) => {
  const value = String(env.CLOUD_PROVIDER ?? '')
    .trim()
    .toLowerCase();
  if (!value) return 'aws';
  if (!CLOUD_PROVIDERS.includes(value))
    throw new Error(`CLOUD_PROVIDER must be one of ${CLOUD_PROVIDERS.join(', ')}`);
  return value;
};

export const onAzure = (env = process.env) => cloudProvider(env) === 'azure';
