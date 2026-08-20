# Preview workflow callers

One file per application repository. Copy the matching one into that repo as
`.github/workflows/preview.yml` — they are kept here so the eight stay in step
with the reusable workflow they call (`../workflows/preview.yml`).

They are thin on purpose. Everything real — the build, the tagging convention,
the label, the sticky comment — lives in the reusable workflow, so changing any
of it is one edit here rather than eight edits across eight repositories. Eight
divergent copies is exactly how the tag convention drifts from
`k8s/argocd/preview-applicationset.yml` and previews start failing with
ImagePullBackOff.

## Before the first one works

**Settings -> Actions -> General -> Access** on THIS repository must allow the
other repositories to reuse its workflows. Without it every caller fails on a
404 that does not say what is wrong.

## Why not extend the existing aws-repository.yml

That workflow builds release images on push to `main` and commits a tag bump
back here. Previews are throwaway images off a PR branch that never touch
`main`. Sharing one workflow would mean a broken preview can block a release —
so they stay separate and fail independently.

| Repository | `ecr_repository` |
|---|---|
| `agents_backend` | `agents-backend` |
| `agents_ui` | `agents-ui` |
| `Dash` | `dash-service` |
| `Flash` | `flash-service` |
| `querier` | `querier-service` |
| `deep-research` | `deep-research` |
| `knowledge` | `knowledge` |
| `meridian` | `meridian-api` |
