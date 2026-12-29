// Keep in sync with wrangler.jsonc.
// After running `npm run types` (`wrangler types`), wrangler generates
// `worker-configuration.d.ts` directly from wrangler.jsonc; keep only the
// secret binding declaration (`PUBLISH_TOKEN`) here if you commit or include
// the generated file.
export interface Env {
  RELEASES: R2Bucket;
  ENV_NAME: string;
  PUBLIC_BASE_URL: string;
  /** Secret configured via `wrangler secret put PUBLISH_TOKEN` (and `.dev.vars` locally). */
  PUBLISH_TOKEN?: string;
}
