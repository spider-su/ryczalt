# Aggregate beta CTA events

Run `node --test workers/beta-events.test.mjs`. For IT, run `npm run test:promo` and build the promo site before Wrangler deploy.
Ryczałt uses static site assets; IT uses generated promo assets. Asset-first routing remains in place and the two allowlisted endpoints accept only same-origin empty POSTs. 
Deploy using authenticated Wrangler and the existing correct Cloudflare account (no static-only dashboard upload):
`npx wrangler deploy`. The Analytics Engine dataset is created on first successful write.
No additional API secrets or credentials are required by the website. Do not copy Cloudflare tokens to a repository.

Query aggregated counts for both sites using the Cloudflare Analytics Engine SQL API with an already authorized Account Analytics Read token:

```sql
SELECT index1 AS app, blob1 AS event, SUM(_sample_interval * double1) AS clicks
FROM smart_box_beta_events
WHERE timestamp > NOW() - INTERVAL '24' HOUR
GROUP BY app, event
ORDER BY app, event
```

This count is best-effort intentional CTA activity, not unique visitors, installs,
or proof of opt-in; it can include bots or repeated clicks. No user identifiers
or form values are stored. No traffic should be manufactured for reporting.
Verify via a labeled operator smoke test (exclude that test from volunteer
engagement evidence), then inspect the dataset after ingestion. The existing
Cloudflare Web Analytics page-view beacon is unchanged.

## Cloudflare Workers Builds

The existing production Worker is linked to this repository with production branch
`main`, root directory `/`, and preview builds disabled. The GitHub App installation
is restricted to the two Ryczałt repositories. Production build and deploy commands:

```sh
node --test workers/beta-events.test.mjs
npx wrangler deploy
```

A merge into `main` triggers the Cloudflare build. Check the build log, deployment
version and live website after changes; a green GitHub CI check alone does not
establish a successful Cloudflare deployment. Keep manual Wrangler deployment as
a recovery option for an already authorized operator. Do not upload the site as
static-only assets, which would remove the event collector.
