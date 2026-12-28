# Managing Snowflake configuration in git: options and a proposal

A starting point for the team discussion on how to keep Snowflake configuration
in git. It uses this folder (`terragrunt-v2`) as the worked example, compares it
with Snowflake's own DCM Projects and the Snowflake CLI, and proposes a split by
layer. Status and versions are as of December 2026.

## The question

We want every Snowflake account to get the same standard setup (roles, grants,
databases, warehouses, integrations, monitoring, cost controls, dashboards),
defined once in git, reviewed in pull requests, and deployed the same way
everywhere. Which tool, or combination of tools, should own which part?

## What exists today

`terragrunt-v2` deploys a full standard setup to a Snowflake account with
Terraform (Snowflake provider 2.22.1) and Terragrunt. It was deployed to a trial
account on 2026-12-28:

- **8 units**, each run separately with its own sign-in role: `security`,
  `warehouses`, `databases`, `integrations`, `users`, `rbac`, `monitoring`,
  `ai_cost_mgmt`. Changing a role never touches a warehouse.
- **About 130 objects**: databases and schemas, warehouses, users, roles and
  around 50 grants, a network policy, storage integrations, the monitoring set
  (12 tables, 15 views, a procedure, 7 tasks) and the AI cost management set
  (7 tables, 2 views, 11 procedures, 5 tasks).
- **Drift check**: after apply, `terragrunt run --all plan` reports no changes
  in any unit.
- **Integrations ready to switch on** (commented examples): Entra ID SSO (SAML2)
  and provisioning (SCIM), email, external access, External OAuth and Snowflake
  OAuth, Iceberg REST catalogs.
- **Protections**: `prevent_destroy` on databases, schemas, roles, users and
  tables; destroy blocked unless `ALLOW_DESTROY=yes`; a plan guard script; a
  per-unit least-privilege role.

See `README.md` for how to run it.

## The options

### 1. Terraform with Terragrunt (what we have)

- **Coverage:** the broadest. Account objects (users, roles, grants, warehouses,
  network policies), every integration type we need, and database objects
  (tables, views, procedures, tasks). Not covered yet: Snowflake Dashboards
  (`.dash`); Streamlit only through the legacy syntax; notebooks only as Code
  Bundles, added as a preview resource in provider 2.23.0 (2026-11-05).
- **State:** a state file per unit. Today it is local; it must move to a shared,
  encrypted bucket with locking before more than one person runs it (the block
  is ready in `root.hcl`). The state holds secret values (API keys, client
  secrets), so the bucket needs tight access.
- **Deletes:** removing an entry plans a drop, but `prevent_destroy` and the
  destroy guard stop it for anything that holds data or access.
- **Reaches beyond Snowflake:** the same tool can manage the AWS IAM roles,
  buckets and Entra objects our integrations depend on.
- **Trade-off:** the provider lags new Snowflake features, and many resources
  are marked preview, with breaking changes possible in minor releases. We pin
  the version and upgrade on purpose.

### 2. Snowflake DCM Projects

Snowflake's native declarative tool, generally available since 2026-08-07.
Objects are defined in SQL with `DEFINE` statements (Jinja-templated for
multiple environments), and Snowflake plans and deploys the difference.

- **Coverage:** databases, schemas, tables, dynamic tables, views, tasks,
  procedures, functions, stages, warehouses, roles and grants, tags and
  policies, network rules, semantic views. Not covered: integrations of any
  kind, users, notebooks, Streamlit, dashboards.
- **State:** none to manage; Snowflake tracks it in the project object.
- **Deletes:** removing a `DEFINE` drops the object on the next deploy. That is
  the declarative model, but there is no equivalent of `prevent_destroy`, so
  reviews have to catch it.
- **Skills:** plain SQL, which more of the team already writes. Definition
  files only allow `DEFINE`, `GRANT` and `ATTACH`, so one-off data changes
  still need another tool.
- **Trade-off:** Snowflake only; nothing outside Snowflake.

### 3. Snowflake CLI (`snow`)

Not a desired-state tool but a deploy tool for the app layer:
`snow streamlit deploy` (current syntax, container runtime),
`snow notebook deploy`, Code Bundles, `snow dcm plan/deploy`. Best for
artifacts that are files rather than objects.

### 4. Git workspaces (Snowsight)

Snowflake Dashboards are `.dash` files in a Workspace, shared by publishing
them as an artifact. A workspace connected to the repo keeps the file
versioned, but publishing is still a step done in Snowsight; there is no
Terraform resource or CLI command for it yet.

## Side by side

| | Terraform / Terragrunt | DCM Projects | Snowflake CLI |
| --- | --- | --- | --- |
| Model | Desired state, plan/apply | Desired state, plan/deploy | Deploy commands |
| Account objects (users, roles, grants, warehouses) | Yes | Roles, grants, warehouses; no users | No |
| Integrations (SSO, SCIM, OAuth, storage, email, external access, catalog) | Yes | No | No |
| Tables, views, procedures, tasks | Yes | Yes | No |
| Notebooks, Streamlit | Partly (Code Bundles preview; legacy Streamlit) | No | Yes |
| Dashboards (`.dash`) | No | No | No (publish in Snowsight) |
| State to manage | Yes (bucket + locking) | No | No |
| Protection against accidental drops | `prevent_destroy`, destroy guard | Review only | n/a |
| Outside Snowflake (AWS, Entra) | Yes | No | No |
| New Snowflake features | Waits for the provider | Usually sooner | Usually sooner |
| Language | HCL | SQL + Jinja | YAML + files |

## Proposal: one repo, split by layer

1. **Platform layer: Terraform/Terragrunt.** Users, roles and grants,
   warehouses, databases and schemas, network policies, all integrations, and
   the standard monitoring and cost-control objects. This is the layer where
   coverage, drift detection and drop protection matter most, and DCM can't
   manage users or integrations.
2. **App layer: Snowflake CLI.** Notebooks (Code Bundles), Streamlit apps, and
   any project-specific objects, deployed from the same repo, ideally by a
   Terragrunt hook or a CI step after the platform layer. Move pieces into
   Terraform as the provider covers them.
3. **Dashboards: Git workspace + publish.** `.dash` files live in the repo; each
   account gets a one-time publish in Snowsight until there is a way to
   automate it.
4. **DCM Projects: optional, for data-model teams.** A good fit for a team that
   owns its own schemas and wants to work in SQL. If used, keep each object in
   exactly one tool: DCM owns a team's schemas and their contents, Terraform
   owns everything else, and neither touches the other's objects.

Rule for all of it: every object has exactly one owner tool, and nothing
managed by a tool is changed by hand.

## Open questions for the team

1. **State bucket:** who owns it, which cloud account, who can read it (it
   holds secrets)?
2. **CI/CD:** plan on every pull request and apply on merge, or apply by hand
   from a reviewed plan? Which service user and key does the pipeline use?
3. **Environments:** one folder per Snowflake account under `environment/`; do
   dev, test and prod accounts get the same standard set with different values?
4. **Existing objects:** import what already exists (`scripts/gen_imports.py`),
   or start with new objects only?
5. **Ownership:** who approves changes to roles and grants versus monitoring
   and cost objects?
6. **DCM:** does any team want to own its schemas in DCM? If so, which schemas?
7. **Provider upgrades:** who tests a new provider version on a non-production
   account before the pin moves?

## What we are waiting on

A weekly check watches the provider, the Snowflake CLI and the Dashboards
release notes for:

- a Terraform resource or CLI command to deploy or publish dashboards;
- `snowflake_streamlit` moving to the current syntax (container runtime, Git);
- `snowflake_code_bundle` leaving preview.

When one lands, the matching part of the app layer can move into Terraform.

## Sources

- Terraform provider releases: https://github.com/snowflakedb/terraform-provider-snowflake/releases
- Provider migration guide (Code Bundles in 2.23.0): https://github.com/snowflakedb/terraform-provider-snowflake/blob/main/MIGRATION_GUIDE.md
- DCM Projects overview: https://docs.snowflake.com/en/user-guide/dcm-projects/dcm-projects-overview
- DCM Projects files (only DEFINE, GRANT, ATTACH; removing a DEFINE drops the object): https://docs.snowflake.com/en/user-guide/dcm-projects/dcm-projects-files
- DCM vs Terraform vs schemachange (supported objects): https://www.celestinfo.com/snowflake-dcm-projects-vs-terraform.html
- Snowflake CLI 2026 release notes: https://docs.snowflake.com/en/release-notes/clients-drivers/snowflake-cli-2026
- Streamlit object types (legacy ROOT_LOCATION vs FROM): https://docs.snowflake.com/en/developer-guide/streamlit/migrations-and-upgrades/overview
- Code Bundles: https://docs.snowflake.com/en/developer-guide/code-bundles/code-bundles
