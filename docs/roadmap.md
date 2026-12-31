# Public roadmap maintenance

The public roadmap is `src/data/roadmap-entries.ts` in
[antgrid-ai/antgrid-site](https://github.com/antgrid-ai/antgrid-site). Keep it in step with
user-facing work.

1. **After agreeing a new feature spec**, offer a pull request here with the spec and a companion
   antgrid-site pull request that adds its roadmap entry. Go ahead without asking again when creating
   pull requests is already authorized. Follow the existing spec conventions, and link to agreed
   specs rather than copying them.
2. **With the implementation pull request**, update the entry in an antgrid-site pull request.
3. **Once the implementation merges**, set the entry to `done` there and link the implementation pull
   request. Release links can follow later and are not required.

Internal changes and routine fixes need no entry unless they materially affect an existing one.
Refresh review dates only after checking the relevant plans. Describe outcomes for the public,
without speculative delivery promises.
