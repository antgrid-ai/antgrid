FROM oven/bun:1.3-alpine

WORKDIR /app

# Root workspace manifests + lockfile
COPY package.json bun.lock bunfig.toml ./

# All workspace manifests must be present for bun to resolve the workspace graph
COPY packages/antgrid-wire/package.json ./packages/antgrid-wire/
COPY packages/antgrid-agents/package.json ./packages/antgrid-agents/
COPY packages/antgrid-memory/package.json ./packages/antgrid-memory/
COPY bridge/package.json ./bridge/
COPY bridge/integrations/package.json ./bridge/integrations/
COPY relay/package.json ./relay/
COPY evals/package.json ./evals/
COPY web/package.json ./web/

# Prisma schema needs to be present before install so the postinstall hook
# (bunx --bun prisma generate) can read it.
COPY web/prisma ./web/prisma

# Install the web workspace. Cannot use --production because the
# postinstall hook runs `bunx --bun prisma generate`; without prisma in
# node_modules, bunx fetches latest from npm (currently 7.x), which is
# incompatible with the Prisma 6 schema. Including devDeps keeps the
# workspace's pinned prisma@^6 in node_modules.
#
# @carbon/styles depends on IBM's whole Plex release (about 200 MB of font files)
# that nothing here reads: the served faces come from @fontsource. Removed in the
# same layer, or the image would still carry them.
RUN bun install --frozen-lockfile --filter antgrid-web \
  && rm -rf node_modules/.bun/@ibm+plex*

# Source
COPY web/src ./web/src
COPY web/tsconfig.json ./web/
COPY web/vite.config.ts ./web/

# antgrid-wire ships TypeScript source (its package.json exports point straight
# at src/index.ts, there is no build output), so the manifest copied above is
# not enough — src/env.ts imports it on the startup path and the container
# would build green and then fail to resolve the module at boot.
COPY packages/antgrid-wire/src ./packages/antgrid-wire/src
COPY packages/antgrid-wire/LICENSE ./packages/antgrid-wire/LICENSE
COPY LICENSE.md LICENSING.md THIRD-PARTY.md SOURCE_OFFER.md ./
COPY web/LICENSE.md ./web/LICENSE.md

# Static assets served by app.ts.
# public/build is excluded by .dockerignore (**/build)
COPY web/public ./web/public

# Build static assets (Vite -> web/public/build/ + manifest.json) that asset.ts
# reads at runtime. public/build is gitignored build output, so it MUST be built
# here — there is nothing to COPY.
RUN bun run --filter antgrid-web build:assets

WORKDIR /app/web
EXPOSE 8787
CMD ["bun", "run", "src/index.ts"]
