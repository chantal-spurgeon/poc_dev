**This is terragrunt-v2.** It is a cleaned-up copy of `../terragrunt`, which is kept unchanged for reference. The units here point at this folder (`snowflake/terragrunt-v2`), not the original. Changes so far are listed in the "Terragrunt folder review" section of the pinned review doc: private key kept out of generated files, corrected state block, stray `terraform.tfvars` removed, `.gitignore` added.

**Snowflake Terragrunt Deployment**

**Make sure Terraform and Terragrunt are installed.** This folder contains `.terraform-version` (1.16.7) and `.terragrunt-version` (1.2.1); `tfenv` and `tgenv` pick those up automatically once the versions are installed. Check `tfenv list-remote` and `tgenv list-remote` for newer stable releases before changing them.

   `brew tap hashicorp/tap`

   `brew install hashicorp/tap/terraform`
 
   `git clone https://github.com/tfutils/tfenv.git ~/.tfenv`
 
   `echo 'export PATH="$HOME/.tfenv/bin:$PATH"' >> ~/.zshrc`
 
   `echo 'export PATH="$HOME/.tfenv/bin:$PATH"' >> ~/.profile`
  
   `ln -s ~/.tfenv/bin/* /usr/local/bin`
  
   `. ~/.zshrc`
 
   `tfenv list-remote`
 
   `tfenv install 1.16.7`
 
   `tfenv use 1.16.7`
 
   `tfenv list`

   `git clone https://github.com/cunymatthieu/tgenv.git ~/.tgenv`
   
   `echo 'export PATH="$HOME/.tgenv/bin:$PATH"' >> ~/.zshrc`
   
   `echo 'export PATH="$HOME/.tgenv/bin:$PATH"' >> ~/.profile`
   
   `ln -s ~/.tgenv/bin/* /usr/local/bin`
   
   `. ~/.zshrc`
   
   `tgenv list-remote`
   
   `tgenv install 1.2.1`
   
   `tgenv list`
   
   `tgenv use 1.2.1` 

 
****************

**RSA Keys for Snowflake (create key as named, and store in ~/.ssh/):**

Encrypted - will prompt for passphrase

`openssl genrsa 2048 | openssl pkcs8 -topk8 -v2 des3 -inform PEM -out snowflake_key.p8`

Unencrypted

`openssl genrsa 2048 | openssl pkcs8 -topk8 -inform PEM -out rsa_key.p8 -nocrypt`

`openssl rsa -in snowflake_key.p8 -pubout -out snowflake_key.pub`

In Snowflake as ACCOUNTADMIN:

`ALTER USER your_snowflake_username SET RSA_PUBLIC_KEY='MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA...';`


****************

**Update your shell profile** (`~/.zshrc`, the macOS default; `~/.bash_profile` if you use bash):

`# Snowflake Authentication Details`

`export TF_VAR_snowflake_user="JOHN_DOE"`

`# The Snowflake provider reads these two directly. They are not written to any file.`

`# Automatically reads your secure local .p8 private key file`

`export SNOWFLAKE_PRIVATE_KEY=$(cat ~/.ssh/snowflake_key.p8)`

`# The decryption passphrase for your private key file (only if the key is encrypted)`

`export SNOWFLAKE_PRIVATE_KEY_PASSPHRASE="YourSecureKeyPassphraseHere"`

(The older `TF_VAR_snowflake_private_key` and `TF_VAR_snowflake_private_key_passphrase` are no longer used.)



****************

Run each unit from its own folder (`environment/snowflake_account_name/<unit>`), in this order: databases, integrations, security, warehouses, users, rbac, then monitoring and ai_cost_mgmt.

**Plan and run**

`terragrunt init`

`terragrunt plan`

`terragrunt apply`

To run every unit in dependency order from `environment/snowflake_account_name`, use `terragrunt run --all plan` (or `apply`). Older Terragrunt versions called this `run-all`. Units list their `dependencies`, so users waits for security and warehouses, and rbac waits for databases, integrations, users and warehouses.

To import resources (example; the key is the one in the unit's `inputs`, here `DB_DATA`):

`terragrunt import 'snowflake_database.managed_dbs["DB_DATA"]' 'DB_DATA'`

**State.** No bucket is assigned yet, so each unit keeps its state as a local file inside its `.terragrunt-cache/` folder. Do not delete `.terragrunt-cache/` while resources exist: the state goes with it. To assign a bucket, enable the `remote_state` block in `root.hcl` (instructions are in the comments there).

****************

**What differs from `../terragrunt`**

| Area | terragrunt (original) | terragrunt-v2 |
| --- | --- | --- |
| Private key | Written into a generated `provider.tf` in each unit's cache | Read by the provider from `SNOWFLAKE_PRIVATE_KEY` / `SNOWFLAKE_PRIVATE_KEY_PASSPHRASE` |
| State block | Commented out, with a key that would not have worked | Commented out, key corrected, notes on locking |
| `terraform.tfvars` | Present; overrode the inputs | Removed |
| Sign-in role | `ACCOUNTADMIN` for every unit | Per unit, from `unit_roles` in `account.hcl` |
| Databases and schemas | Could be dropped by editing or renaming an input key | `prevent_destroy` (see below) |
| `SECURITY_ADMIN_CUSTOM` | Inherited `SECURITYADMIN` (so SYSADMIN did too) | Holds the `SNOWFLAKE.SECURITY_VIEWER` database role only |
| Users | `default_warehouse` and `network_policy` were ignored; people could not use `rsa_public_key` | All three are applied |
| Secondary roles | `["\"ALL\""]` always resolved to `NONE` | `["ALL"]` |
| Variables | `map(any)`, so every role listed every key | Typed objects with defaults; list only what you set |
| `ignored_privileges` | Dropped silently | Warning on every plan, plus `terragrunt output ignored_privileges` |
| Unused variables | About six | Removed |

**Things to know**

- *Roles per unit.* Your Snowflake user needs each role in `unit_roles` granted. If a unit fails with "insufficient privileges", that unit's role is the first thing to check. `integrations` stays on `ACCOUNTADMIN` because `CREATE INTEGRATION` needs it; the better fix is a custom role holding only that privilege.
- *Retiring a database or schema.* `prevent_destroy` makes Terraform stop with an error instead of dropping one. To remove it from Terraform without dropping it, run `terragrunt state rm 'snowflake_database.managed_dbs["<key>"]'` and then delete the entry. To actually drop it, drop it in Snowflake yourself, then remove the entry and the state.
- *Ignored privileges.* `OWNERSHIP` on all/future object grants and `MODIFY` on schemas are accepted but not applied, and the plan warns about them. The example roles use neither; to own a whole schema, use `OWNERSHIP` in `schema_privileges` (as `DATA_EDITOR` does for `DB_DATA.STAGING`).
- *Secondary roles on existing users.* The user resources have `ignore_changes` on `default_secondary_roles_option`, so fixing the value above affects only users created after the fix. Remove that `lifecycle` block if you want existing users updated (it may have been added to hide a provider diff, so check the first plan).
- *Typos in typed inputs.* Terraform drops attribute names a type does not list instead of failing, so a misspelled setting is ignored. If a setting has no effect, compare its spelling with `variables.tf`.
- *Testing status.* `terragrunt run --all plan` has run cleanly on a trial account for every unit up to rbac; monitoring and ai_cost_mgmt can only plan once rbac has been applied, because they sign in with roles rbac creates. Nothing has been applied yet.

****************

**Monitoring unit (tables, views, procedures, tasks)**

`environment/snowflake_account_name/monitoring` creates the standard monitoring set in `DB_ADMIN.MONITORS`:

| Object | Kind | What it does |
| --- | --- | --- |
| `EGRESS_BY_ROLE_MONTHLY` | table | Estimated egress cost per role per month |
| `REFRESH_EGRESS_BY_ROLE_MONTHLY` | procedure | Recomputes this and last month (safe to re-run) |
| `REFRESH_EGRESS_BY_ROLE_MONTHLY_TASK` | task | Calls the procedure daily at 6:00 AM Central |
| `V_EGRESS_REPORT` | view | The table with currency formatting |
| `POOL_STATE_LOG` | table | `SHOW COMPUTE POOLS` snapshots |
| `CAPTURE_POOL_STATE` | task | Takes a snapshot every 10 minutes, keeps 90 days |
| `UTIL_HOURLY`, `ERRORS_HOURLY`, `SERVICE_EVENTS_HOURLY` | tables | Hourly CPU/memory percentiles, error-like log lines and service events per pool and service |
| `ROLLUP_POOL_TELEMETRY` | task | At :05 each hour, summarises the last completed hour of the event table into the three tables above, and trims all history tables to 90 days |
| `SERVICE_STATE_LOG` | table | `SHOW SERVICES IN ACCOUNT` snapshots |
| `CAPTURE_SERVICE_STATE` | task | Takes a snapshot every 10 minutes, keeps 90 days |
| `POOL_CHANGE_LOG` | table | Written by hand before and after a pool setting change (rollback aid) |
| `V_POOL_DAILY`, `V_POOL_CREDITS_DAILY` | views | Suspends/resumes/time at max nodes, and credits per day |
| `V_HEADROOM_7D` | view | Peak CPU/memory per service over 7 days |
| `V_DAILY_SCORECARD` | view | Credits, suspends/resumes, time at max nodes, errors and restart-like events per pool per day |
| `V_POOL_KEEPERS_NOW` | view | Services currently keeping each pool awake |
| `V_SERVICE_RUNNING_HOURS_DAILY`, `V_SERVICE_PCT_OF_DAY`, `V_DAILY_KEEPERS` | views | How long each service ran per day, as hours and as a share of the day |
| `V_IDLE_BUT_RUNNING_24H` | view | Services that were RUNNING while their CPU stayed near zero |
| `POOL_SUSPEND_LOG`, `SUSPEND_POOL_IF_IDLE` | table, task | Optional: suspends one pool on weekday evenings if idle; also trims `POOL_SUSPEND_LOG` to `retention_days` after each run. Not created unless `idle_suspend_pool` is set |
| `NOTEBOOK_INVENTORY_LOG`, `NOTEBOOK_DESCRIBE_LOG` | tables | Daily `SHOW NOTEBOOKS` and `DESCRIBE NOTEBOOK` rows, stored whole as VARIANT |
| `CAPTURE_NOTEBOOK_CONFIG` | task | Fills the two tables above daily at 6:15 AM Central. **Created stopped** |
| `NOTEBOOK_SERVICE_LOG`, `CAPTURE_NOTEBOOK_SERVICES` | table, task | Notebook-managed services every 10 minutes. **Task created stopped** |
| `V_NOTEBOOK_INVENTORY`, `V_NOTEBOOK_IDLE_SETTINGS`, `V_NOTEBOOK_SERVICES_NOW` | views | Latest notebook list, idle-shutdown setting per notebook, notebook services running now |
| `V_NOTEBOOK_ACTIVITY_24H` | view | Hours each notebook service ran in the last 24h against the CPU it used (reads `UTIL_HOURLY`) |
| `V_NOTEBOOK_CREDITS_DAILY` | view | Credits and execution hours per notebook per day |

How it fits together:

- The SQL is in `monitoring/sql/*.sql.tftpl`. `${monitor_schema}` in those files is replaced with `local.schema` (top of the unit), so the schema name is written once. Edit the `.sql.tftpl` files to change the logic; edit `terragrunt.hcl` to change names, schedules and columns.
- To get the same monitoring in another account, copy the `monitoring` folder (with `sql/`) into that account's folder. Change `local.schema` if needed. The databases and rbac units need the same `DB_ADMIN.MONITORS` schema and `MONITOR_ADMIN` role there.
- The unit signs in as `MONITOR_ADMIN` (see `unit_roles`), which is created in the rbac unit with only what these objects need: create rights on that schema, `EXECUTE TASK` and `EXECUTE MANAGED TASK`, `IMPORTED PRIVILEGES` on `SNOWFLAKE`, the `SNOWFLAKE.EVENTS_VIEWER` application role (event table view), and `MONITOR` and `OPERATE` on the pools in rbac's `monitored_compute_pools`. The Terraform user (`TF_VAR_snowflake_user`) is added to `granted_users` automatically (rbac's `unit_runners`), because the unit cannot sign in otherwise; add anyone else who runs the unit to `unit_runners`. That last privilege lets the role read all of ACCOUNT_USAGE, including query text, so grant `MONITOR_ADMIN` sparingly.
- Order: databases, then rbac, then monitoring. `terragrunt run --all apply` follows the `dependencies` blocks.
- Tasks are serverless unless `local.warehouse` names a warehouse.
- Tables are never dropped by Terraform (`prevent_destroy`), because they hold history. If a plan wants to replace one, it stops. Change the table with `ALTER TABLE` in SQL instead.
- Adding more monitors is the same pattern: a table entry, a `.sql.tftpl` file for the procedure or view, a task entry. A view that reads another view in the same list needs `after_other_views = true` so it is created after the others (one level of nesting).
- Settings at the top of the unit: `event_view` (the event table view the rollup reads), `retention_days`, `snapshot_minutes` (keep equal to the capture schedules; it turns snapshot counts into hours), `idle_cpu_cores` (CPU below this counts as idle).
- **`SUSPEND_POOL_IF_IDLE` is off by default** (`idle_suspend_pool = null`). Setting a pool name creates the task *stopped* (`started = false`). Once it is started it suspends that pool at :00 and :30 between 8 and 11 PM Eastern whenever no container CPU was busy and no job service ran in the last 30 minutes. If other people's notebooks share that pool, they lose their session. The role gets OPERATE on the pool from rbac: keep the pool in rbac's `monitored_compute_pools`.
- Converted from `scripts/compute_pool_monitoring_sql_only.sql`, `compute_pool_monitoring_services_addon.sql`, `suspend_pool_if_idle.sql` `egress_by_role_task.sql` and `notebook_monitoring.sql` (the last one's `MONITOR_DB.OPS` became `${monitor_schema}`, and its fixed 90 days and 10 minutes became `retention_days` and `snapshot_minutes`). The `EXECUTE TASK` and `ALTER TASK ... RESUME` lines in the originals are replaced by `started = true`. The commented discovery queries, the warehouse-side query and the "how to read the scorecard" notes were left in the original files.

Extra checks for the telemetry and services objects (none of the SQL has been run against an account):

- `SELECT COUNT(*) FROM SNOWFLAKE.TELEMETRY.EVENTS_VIEW` as `MONITOR_ADMIN`. rbac now grants the `SNOWFLAKE.EVENTS_VIEWER` application role for this; if the query still fails, that role name or the grant (made by the rbac unit as `SECURITYADMIN`) is the first thing to check. Also confirm the account's active event table.
- The metric, attribute and event names in `rollup_pool_telemetry.sql.tftpl` come from the original script, which says to confirm them with its discovery queries first.
- `SHOW SERVICES IN ACCOUNT` and `SHOW COMPUTE POOLS` only list what the role can see. rbac grants `MONITOR` on the pools in `monitored_compute_pools`, so `POOL_STATE_LOG` fills for those. Services are not covered: Snowflake has no account-wide grant on services, so `SERVICE_STATE_LOG` and `NOTEBOOK_SERVICE_LOG` only show services `MONITOR_ADMIN` has a privilege on. Grant `MONITOR` on the services (or future grants per schema) where you need them.
- The column `default` on `POOL_CHANGE_LOG.CHANGED_AT` uses a provider feature (`default { expression }`) I have not run; if the plan rejects it, remove `default_expression` and fill the column when you insert.

Things to check on the first run:

- **Provider version.** `versions.tf` is `~> 2.22.1`. The task, table, view and procedure arguments here follow the 2.21/2.22 documentation. If anything breaks, check the migration guide before changing the pin.
- **Preview features.** `root.hcl` enables `snowflake_table_resource` and `snowflake_procedure_sql_resource`, following the name pattern of `snowflake_storage_integration_resource`. If `terragrunt init` or `plan` rejects a name, the error lists the valid ones. If tasks or views are also preview in your version, add them the same way.
- **Compute pool visibility.** `SHOW COMPUTE POOLS` only returns pools the task's owner role can see. rbac grants `MONITOR` and `OPERATE` on each pool in `monitored_compute_pools` (default `SYSTEM_COMPUTE_POOL_CPU`). Every pool listed there must exist or the rbac apply fails: check with `SHOW COMPUTE POOLS;` first, and empty the list on an account without one.
- **Plan differences.** Column types are written as Snowflake reports them, and view statements contain commas and parentheses, which the provider warns can cause a recurring diff. Look at the first plan after apply: it should show no changes.
- **Terragrunt functions.** The unit uses `templatefile()` and `get_terragrunt_dir()` inside `inputs`. Terragrunt supports Terraform's built-in functions, but this has not been run.
- **Versions.** This code targets provider 2.22.1, Terraform 1.16.7 and Terragrunt 1.2.1, the latest stable releases on 2026-10-30 (Terraform 1.17 and Terragrunt 1.2.0 were still release candidates). Provider 2.22.0 turned on nine "experiments" by default, including `INHERITED_GRANTS` and `GRANTS_SAFE_DESTROY`, which can change how grants are read and removed. Read the provider's migration guide for 2.21 to 2.22 before the first apply, and look closely at the grant lines in the first plan.

Notebook monitoring checks (the original script flags these as unconfirmed):

- **Both notebook tasks are created stopped**, as the original script asked. Run each once by hand (`EXECUTE TASK DB_ADMIN.MONITORS.CAPTURE_NOTEBOOK_CONFIG;`, same for `CAPTURE_NOTEBOOK_SERVICES`), check the results, then set `started = true` for each in the monitoring unit and apply.
- **Field names.** `SHOW NOTEBOOKS` and `DESCRIBE NOTEBOOK` aren't fully documented, so rows are stored whole. `V_NOTEBOOK_IDLE_SETTINGS` assumes the field is `idle_auto_shutdown_time_seconds`. After the first capture, list the real fields with `SELECT DISTINCT f.key FROM DB_ADMIN.MONITORS.NOTEBOOK_DESCRIBE_LOG d, LATERAL FLATTEN(INPUT => d.raw) f;` and edit `sql/v_notebook_idle_settings.sql.tftpl` if it differs.
- **Service filter.** `CAPTURE_NOTEBOOK_SERVICES` keeps rows where `managing_object_domain ILIKE '%NOTEBOOK%'`. Check the real value with `SELECT DISTINCT managing_object_domain FROM DB_ADMIN.MONITORS.SERVICE_STATE_LOG WHERE managing_object_domain IS NOT NULL;` and edit the template if needed.
- **Visibility.** `SHOW NOTEBOOKS IN ACCOUNT` and `DESCRIBE NOTEBOOK` only cover notebooks `MONITOR_ADMIN` can see. Failed describes are logged as `{"error":"describe failed"}`; privileges are the usual cause.

****************

**AI cost management unit (budgets, enforcement, CoCo exceptions, monthly-quota exceptions, dashboard backend)**

`environment/snowflake_account_name/ai_cost_mgmt` creates these objects in `DB_ADMIN.CORTEX_CODE`, signing in as the `AI_COST_ADMIN` role:

| Object | Kind | What it does |
| --- | --- | --- |
| `AI_ROLE_BUDGETS` | table | Monthly credit limit per tier role. The rows (e.g. 50 and 100) are data: insert them in SQL |
| `AI_ENFORCEMENT_LOG` | table | One row per revoke and per monthly re-grant |
| `ENFORCE_CORTEX_AI_LIMITS` + `_TASK` | procedure, task | Hourly: revokes the tier role from users over budget. **Task created stopped** (see below) |
| `RESET_ALL_AI_ACCESS` + `_TASK` | procedure, task | 1st of the month: re-grants tier roles. Two versions, chosen by `reset_scope` (below). **Task created stopped** |
| `AI_DASH_USAGE_DAILY`, `AI_DASH_USER_STATUS`, `AI_DASH_COCO_24H` | tables | The dashboard's data, rebuilt hourly, Time Travel 0 days. Usage keeps `dash_keep_months` of history (default 6) |
| `REFRESH_AI_USAGE_DASHBOARD(P_BACKFILL)` + `_TASK` | procedure, task | Hourly at :15: rebuilds the last ~31 days of usage and the two snapshot tables. Read-only on enforcement. `TRUE` reloads the full retention period |
| `COCO_LIMIT_EXCEPTION_LOG` | table | One row per user per approved CoCo daily-limit exception |
| `COCO_LIMIT_EXCEPTIONS_ACTIVE` | view | Current exceptions, for the UI and the dashboard |
| `COCO_APPLY_EFFECTIVE_LIMIT`, `COCO_GRANT_LIMIT_EXCEPTION`, `COCO_REVOKE_LIMIT_EXCEPTION`, `COCO_EXPIRE_LIMIT_EXCEPTIONS` | procedures | Apply, grant, revoke and expire exceptions |
| `COCO_EXPIRE_LIMIT_EXCEPTIONS_TASK` | task | Hourly at :05: ends expired exceptions |
| `AI_QUOTA_EXCEPTION_LOG` | table | One row per approved monthly-quota exception (temporary `AI_MASTER` grant) |
| `AI_QUOTA_EXCEPTIONS_ACTIVE` | view | Current monthly-quota exceptions, for the UI |
| `AI_APPLY_QUOTA_EXCEPTION`, `AI_GRANT_QUOTA_EXCEPTION`, `AI_REVOKE_QUOTA_EXCEPTION`, `AI_EXPIRE_QUOTA_EXCEPTIONS` | procedures | Apply, grant, revoke and expire monthly-quota exceptions |
| `AI_EXPIRE_QUOTA_EXCEPTIONS_TASK` | task | Hourly at :10: ends expired monthly-quota exceptions |

Tier roles: `AI_JUNIOR` (standard budget, `quota_base_role`) and `AI_MASTER` (higher budget, also the monthly-quota exception role, `quota_exception_role`). Every procedure takes the role names from those two settings.

How it fits together:

- **Schemas** are set once at the top of the unit: `ai_schema`, `dash_schema` and `exceptions_schema`, all `DB_ADMIN.CORTEX_CODE`. They are separate settings so a group of objects can move to its own schema later; if one does, add matching schema privileges for `AI_COST_ADMIN` in rbac.
- **Dashboard history.** `dash_keep_months` (default 6) is how many months of usage `AI_DASH_USAGE_DAILY` keeps, including the current one. The hourly run only rebuilds the last ~31 days, so after the first apply, or after raising the setting, load the older months once with `CALL DB_ADMIN.CORTEX_CODE.REFRESH_AI_USAGE_DASHBOARD(TRUE);` (a larger one-time `ACCOUNT_USAGE` scan). Lowering it needs no backfill: the next run deletes the older rows.
- **Dashboard tables** keep Time Travel at 0 days because they are rebuilt every hour. The schema is permanent (the budgets and exception logs are an audit trail), so the dashboard tables still get Snowflake's 7-day Fail-safe.
- **Dashboard app.** Point the Streamlit app's `SCHEMA` setting at `DB_ADMIN.CORTEX_CODE`.
- **Procedure arguments** are declared in UPPER CASE. The provider quotes argument names, so `P_DAYS` is what the bodies' unquoted `p_days` resolves to. A validation rule enforces it.
- **`enforcement_started = false`** creates the enforcement and reset tasks stopped. A new account shouldn't start revoking roles on the first apply. Run `CALL DB_ADMIN.CORTEX_CODE.ENFORCE_CORTEX_AI_LIMITS();` by hand, check the log, then set it to `true`. In an account whose tasks already run, set it to match their state.
- **Session timezone.** The enforcement, reset and refresh procedures take "this month" from the task's session `TIMEZONE` parameter (the account default unless set), not from the cron timezone. Keep the three tasks on the same `TIMEZONE`.
- **Monthly-quota exceptions** raise one user's monthly budget by granting `AI_MASTER` for a while. Enforcement checks each tier role a user holds against that role's budget, so a user holding both roles keeps access until they pass the `AI_MASTER` budget. The UI calls `AI_GRANT_QUOTA_EXCEPTION('USER', 'APPROVER', 'reason / ticket', NULL)`: `NULL` days runs until the next monthly reset; 1 to 31 sets a fixed length. When the last active request for a user ends, `AI_APPLY_QUOTA_EXCEPTION` revokes the role and gives back `AI_JUNIOR`, unless enforcement revoked that role this month (then it waits for the reset). This covers a gap in the reset: it skips users who hold any tier role, so a user still on the exception role at the reset would otherwise end up with none. The grant is refused for users who already hold `AI_MASTER` outside an exception, or who used up its budget this month. These procedures never write to `AI_ENFORCEMENT_LOG`; they read it. Default expiry uses the caller's session `TIMEZONE`: give the UI's session the same `TIMEZONE` as the tasks.
- **Reset versions (`reset_scope`).** `"roles"` (the default): only members of the eligible roles get a tier role back. `"all_users"`: every eligible user (active, enabled, `PERSON`-type, name ending in `user_domain`, not `SVC_`/`E_`) without a tier role gets `AI_JUNIOR`, or `AI_MASTER` if they're in `master_source_role`. Rules shared by both, listed at the top of each template: a role held only through an active monthly-quota exception doesn't count as having an AI role; service accounts are skipped with `STARTSWITH`, not `LIKE` (in `LIKE`, `_` matches any character); one role per user; and one failed `GRANT` doesn't stop the loop. Both need `AI_QUOTA_EXCEPTION_LOG` to exist.
- **Who the reset covers** is set at the top of the unit, not in the SQL: `user_domain` (`""` = every user), `eligible_role_pattern` and `eligible_role_exclude` (`LIKE` patterns on role names), and `master_source_role`.
- **Manual assignments.** Users who should always get a specific tier role are read from `ai_cost_mgmt/manual_assignments.json` (gitignored, so people's names stay out of the repo; copy `manual_assignments.json.example`). No file means nobody; a file that isn't valid JSON stops the plan.
- **Rollout to everyone.** The `"all_users"` reset *is* the rollout script. Run the preview query (the cursor query from `sql/reset_all_ai_access_all_users.sql.tftpl` as a plain `SELECT`) and review the list, set `reset_scope = "all_users"`, apply, then `CALL DB_ADMIN.CORTEX_CODE.RESET_ALL_AI_ACCESS();` once by hand. After that, the monthly task keeps everyone covered, and new users get `AI_JUNIOR` at setup or, at the latest, on the 1st.
- Order: databases, then rbac, then ai_cost_mgmt.

Roles from rbac. With `create_ai_cost_roles = true` (the default, for a new or test account) the rbac unit creates `AI_JUNIOR` and `AI_MASTER` (each with `SNOWFLAKE.CORTEX_USER`, handed to `AI_COST_ADMIN` with `owner_role`) and `COCO_EXCEPTION_UI`. In an account where these roles already exist, set it to `false`, or import them first and then set `true`. A tier role only limits anything once `CORTEX_USER` is revoked from `PUBLIC`; that is an account decision and stays manual. After the ownership transfer the rbac unit can still grant and revoke the tier roles but cannot change their comments.

Granted by hand (not in Terraform, on purpose). `AI_COST_ADMIN` gets only create rights and `IMPORTED PRIVILEGES` from rbac (and ownership of the tier roles when rbac creates them). Three more things are powerful enough that they should be deliberate:

```sql
-- 1. Enforcement and reset revoke and grant the tier roles. The procedures run as
--    CALLER, so the task owner (AI_COST_ADMIN) must own those roles. Only needed
--    when rbac does not create them (create_ai_cost_roles = false).
GRANT OWNERSHIP ON ROLE AI_JUNIOR TO ROLE AI_COST_ADMIN COPY CURRENT GRANTS;
GRANT OWNERSHIP ON ROLE AI_MASTER TO ROLE AI_COST_ADMIN COPY CURRENT GRANTS;

-- 2. The exception procedures ALTER USER the three CoCo daily-limit parameters
--    (as OWNER). That needs a role able to modify those users: ACCOUNTADMIN or a
--    role with enough privileges on the user objects. Decide this with your
--    security team; it isn't granted here.

-- 3. Access for the exception UI and the dashboard app. rbac creates
--    COCO_EXCEPTION_UI; <APP_OWNER_ROLE> is a placeholder.
GRANT USAGE ON DATABASE DB_ADMIN TO ROLE COCO_EXCEPTION_UI;
GRANT USAGE ON SCHEMA DB_ADMIN.CORTEX_CODE TO ROLE COCO_EXCEPTION_UI;
GRANT USAGE ON PROCEDURE DB_ADMIN.CORTEX_CODE.COCO_GRANT_LIMIT_EXCEPTION(VARCHAR, VARCHAR, NUMBER, VARCHAR, VARCHAR, NUMBER) TO ROLE COCO_EXCEPTION_UI;
GRANT USAGE ON PROCEDURE DB_ADMIN.CORTEX_CODE.COCO_REVOKE_LIMIT_EXCEPTION(VARCHAR, VARCHAR) TO ROLE COCO_EXCEPTION_UI;
GRANT SELECT ON VIEW DB_ADMIN.CORTEX_CODE.COCO_LIMIT_EXCEPTIONS_ACTIVE TO ROLE COCO_EXCEPTION_UI;
GRANT USAGE ON PROCEDURE DB_ADMIN.CORTEX_CODE.AI_GRANT_QUOTA_EXCEPTION(VARCHAR, VARCHAR, VARCHAR, NUMBER) TO ROLE COCO_EXCEPTION_UI;
GRANT USAGE ON PROCEDURE DB_ADMIN.CORTEX_CODE.AI_REVOKE_QUOTA_EXCEPTION(VARCHAR, VARCHAR) TO ROLE COCO_EXCEPTION_UI;
GRANT SELECT ON VIEW DB_ADMIN.CORTEX_CODE.AI_QUOTA_EXCEPTIONS_ACTIVE TO ROLE COCO_EXCEPTION_UI;

GRANT USAGE ON DATABASE DB_ADMIN TO ROLE <APP_OWNER_ROLE>;
GRANT USAGE ON SCHEMA DB_ADMIN.CORTEX_CODE TO ROLE <APP_OWNER_ROLE>;
GRANT SELECT ON TABLE DB_ADMIN.CORTEX_CODE.AI_DASH_USAGE_DAILY TO ROLE <APP_OWNER_ROLE>;
GRANT SELECT ON TABLE DB_ADMIN.CORTEX_CODE.AI_DASH_USER_STATUS TO ROLE <APP_OWNER_ROLE>;
GRANT SELECT ON TABLE DB_ADMIN.CORTEX_CODE.AI_DASH_COCO_24H TO ROLE <APP_OWNER_ROLE>;
```

Grants made by hand on a view or procedure are lost if Terraform ever replaces that object (for example after a body change that forces re-creation). Check the plan for replacements of the two `..._ACTIVE` views and the four UI procedures, and re-run section 3 if they are replaced.

Bringing existing objects under management. In an account that already has some of these objects, before the first apply there:

1. **Check the table definitions.** Compare `DESC TABLE` for `AI_ROLE_BUDGETS` and `AI_ENFORCEMENT_LOG` with the columns in the unit (marked `CHECK`), including the name of the log's timestamp column (assumed `LOGGED_AT`). If the name differs, change it in the unit and in `sql/refresh_ai_usage_dashboard.sql.tftpl` (3 places).
2. **Check the task names and schedules** (marked `CHECK`) against `SHOW TASKS IN SCHEMA DB_ADMIN.CORTEX_CODE;`.
3. **Import**, then plan. The ID formats below follow the provider's identifiers guide but haven't been verified against 2.22: try one, and adjust if it's rejected.
   ```
   # databases unit
   terragrunt import 'snowflake_database.managed_dbs["DB_ADMIN"]' 'DB_ADMIN'
   # ai_cost_mgmt unit (one per object; procedures include their argument types)
   terragrunt import 'snowflake_table.managed_tables["DB_ADMIN.CORTEX_CODE.AI_ROLE_BUDGETS"]' '"DB_ADMIN"."CORTEX_CODE"."AI_ROLE_BUDGETS"'
   terragrunt import 'snowflake_procedure_sql.managed_procedures["DB_ADMIN.CORTEX_CODE.ENFORCE_CORTEX_AI_LIMITS"]' '"DB_ADMIN"."CORTEX_CODE"."ENFORCE_CORTEX_AI_LIMITS"()'
   terragrunt import 'snowflake_task.managed_tasks["DB_ADMIN.CORTEX_CODE.ENFORCE_CORTEX_AI_LIMITS_TASK"]' '"DB_ADMIN"."CORTEX_CODE"."ENFORCE_CORTEX_AI_LIMITS_TASK"'
   ```
4. **Plan and run the plan guard.** Expect procedures to show an update the first time if their bodies were formatted differently. They shouldn't be replaced: if the plan shows a replacement, stop and check before applying.
5. **The procedures' owner changes** if they were created by another role. Snowflake procedures run as their owner (or caller), so confirm `AI_COST_ADMIN` holds the hand grants above before the first enforcement run.

Known issues in the enforcement procedure (not fixed yet):

- `GRANTS_TO_USERS` lags up to about two hours, so a user revoked at 10:00 can be revoked and logged again at 11:00.
- One failed `REVOKE` stops the loop for every user after it.
- A user revoked late on the last day of the month can still look like a role holder when the reset runs, and is skipped for a whole month.
- CoCo in Snowsight and Desktop is not counted toward the monthly budget (only the CLI is). The dashboard shows it as "not counted".

****************

**Integrations (Entra ID SSO and provisioning, email, external access, OAuth, Iceberg catalogs)**

`integrations.tf` adds these integration types to the module. Each input defaults to `{}`, so nothing is created until a unit fills one in. `environment/snowflake_account_name/integrations/terragrunt.hcl` has a commented example of each; only the storage integrations are active.

| Input | Resource | Use |
| --- | --- | --- |
| `saml2_integrations` | `snowflake_saml2_integration` | SSO, e.g. Microsoft Entra ID |
| `scim_integrations` | `snowflake_scim_integration` | User and role provisioning from Entra ID / Okta |
| `email_integrations` | `snowflake_email_notification_integration` (preview) | Email from alerts and tasks |
| `network_rules`, `generic_secrets`, `external_access_integrations` | `snowflake_network_rule`, `snowflake_secret_with_generic_string`, `snowflake_external_access_integration` (preview) | Calling outside APIs from procedures, UDFs, notebooks and apps |
| `external_oauth_integrations` | `snowflake_external_oauth_integration` | Accept tokens from your IdP (Power BI, custom apps) |
| `oauth_custom_client_integrations` | `snowflake_oauth_integration_for_custom_clients` | Snowflake-issued OAuth tokens for an app you register |
| `catalog_integrations`, `catalog_integration_secrets` | `snowflake_catalog_integration_iceberg_rest` | Iceberg tables in Open Catalog / Polaris, AWS Glue or another REST catalog |

To turn one on: put in the real values, uncomment it, and uncomment whatever its "Needs" line names. Plan, then apply the integrations unit (it signs in as `ACCOUNTADMIN`, because creating integrations needs `CREATE INTEGRATION`).

- **Secrets stay out of git.** API keys, OAuth client secrets and bearer tokens are read with `get_env("NAME")` in the unit and passed in the sensitive `generic_secrets` / `catalog_integration_secrets` inputs. `get_env` without a default stops the plan if the variable isn't set. The values still end up in Terraform state, which is one more reason to keep state in an encrypted bucket (`root.hcl`, remote state).
- **String flags.** In the SAML2 and custom-client OAuth integrations, `enabled` and the other on/off settings are strings: `"true"` or `"false"`. Leave them out for Snowflake's default.
- **Preview resources.** Email and external access integrations are preview resources in the provider; `root.hcl` already lists them in `preview_features_enabled`.

Steps outside Terraform, per integration:

1. **Entra ID SSO (SAML2).** Create a Snowflake enterprise application in Entra and copy its Login URL, Microsoft Entra Identifier and signing certificate (Base64, one line, no BEGIN/END lines) into the example. Each user's Snowflake `LOGIN_NAME` (or email) must match the name Entra sends. After apply, `DESC SECURITY INTEGRATION ENTRA_ID_SSO;` shows the Snowflake ACS and issuer URLs to enter in Entra.
2. **Entra ID provisioning (SCIM).** Uncomment `AAD_PROVISIONER` and the `ACCOUNTADMIN` entry in rbac (apply rbac first), then the SCIM example. After apply, run `SELECT SYSTEM$GENERATE_SCIM_ACCESS_TOKEN('ENTRA_ID_PROVISIONING');` and paste the token into the Entra provisioning settings. If the account uses a network policy, Entra's IP ranges must be allowed for SCIM (`network_policy` on the integration). Users and roles created this way are owned by `AAD_PROVISIONER`, so keep them out of the users and rbac units.
3. **Email.** Recipients must be verified email addresses of users in the account. Roles that send mail need `USAGE` on the integration: add it with `integration_privileges` in rbac (e.g. for `MONITOR_ADMIN`). Test with `CALL SYSTEM$SEND_EMAIL('EMAIL_ALERTS', 'you@example.com', 'Test', 'Hello');`.
4. **External access.** Uncomment the `INTEGRATIONS` schema in the databases unit too. Roles that create the functions or procedures need `USAGE` on the integration and `READ` on the secret; the function then names them with `EXTERNAL_ACCESS_INTEGRATIONS = (EXAMPLE_API_ACCESS)` and `SECRETS = ('api_key' = DB_ADMIN.INTEGRATIONS.EXAMPLE_API_KEY)`.
5. **OAuth.** External OAuth needs an Entra app registration for the Snowflake resource (its application ID URI is the audience, and its scopes name the Snowflake roles, e.g. `session:role:DATA_EDITOR`). For a custom client, read the client ID and secret after apply with `SELECT SYSTEM$SHOW_OAUTH_CLIENT_SECRETS('EXAMPLE_APP_OAUTH');` and hand them to the app's owner.
6. **Iceberg catalog.** Open Catalog / Polaris needs a service connection (client ID and secret) in the catalog; AWS Glue needs an IAM role that trusts Snowflake (`DESC CATALOG INTEGRATION` shows the IAM user ARN and external ID to put in its trust policy). Then create Iceberg tables or a catalog-linked database that use the integration.

Not tested: none of these could be created on the trial account (no identity provider, catalog or outside API). A plan confirms the code matches the provider's schema, since Terraform checks every resource block even when its input is empty; the first apply of each will be its real test.

## Protections against destroying objects and disturbing existing grants

Three layers, from outermost to innermost.

1. **Destroy hook (root.hcl).** `terragrunt destroy` and `terragrunt run --all destroy`
   stop immediately unless `ALLOW_DESTROY=yes` is set. Test: run `terragrunt destroy`
   in one unit without the variable; it must print `BLOCKED` and exit non-zero.
   Unverified: that a hook in `root.hcl` merges with each unit's own `terraform { source }`
   block. If the test does not block, move the `terraform { source = ... }` line into
   `root.hcl` or copy the hook into each unit.
2. **`prevent_destroy` (main.tf).** Terraform refuses any plan that destroys or replaces
   databases, replica databases, schemas, warehouses, network policies, storage
   integrations, account roles, users (both kinds), schema ownership grants and tables.
   A rename of a protected object is a replacement, so it is blocked too.
   Not protected, on purpose: views, procedures, tasks (they are code and are rebuilt),
   and the privilege/role grants (see 3).
   Limit: it only applies while the resource block still exists. Deleting a map entry from
   a unit's inputs removes the resource instance from the plan; for `for_each` resources that
   removes the instance and Terraform will then try to destroy it and fail on prevent_destroy.
   To retire an object deliberately: `terragrunt state rm '<address>'` (leaves it in Snowflake),
   or remove it after setting `ALLOW_DESTROY=yes` and temporarily deleting the lifecycle line.
3. **Plan guard (`scripts/plan_guard.py`).** Run after every plan:
   ```
   terragrunt plan -out=tfplan
   terragrunt show -json tfplan > plan.json
   python3 ../../../scripts/plan_guard.py plan.json
   ```
   It fails on any delete or replace, and also on any grant being revoked (add
   `--allow-grant-revokes` once you have read them). Grants being added are listed.
   It reads Terraform's JSON plan, which has a stable format, but it has only been tested
   against hand-written plan files here, not a real plan.

### Grants that already exist in the account

- Terraform only manages what is in state. A grant made by hand is not touched by plans,
  except that the privilege-grant resources for a role/object pair manage the listed privileges
  only (not every privilege on that object). Whether the 2.22 provider changes this default
  (`strict_privilege_management`, and the experiments enabled by default in 2.22.0) was not
  confirmed from the documentation reachable here: check the first plan for unexpected revokes.
- Creating a grant that already exists is not an error in Snowflake, but Terraform then owns it
  and removes it if you later delete it from config. Run the plan guard before applying so that
  new grants are listed, and `terragrunt import` anything you want kept under management first.
- Roles created outside Terraform are never destroyed: they are not in state. Only SYSADMIN,
  SECURITYADMIN, ACCOUNTADMIN, USERADMIN and PUBLIC are skipped by name when granting.
- New validation on `account_roles`: no role may inherit ACCOUNTADMIN, SECURITYADMIN or
  USERADMIN, no users may be assigned to those three, and `account_privileges` may not
  contain ALL, ALL PRIVILEGES or MANAGE GRANTS.
- Ownership transfers (`schema_ownership`) use `outbound_privileges = "COPY"` so existing
  grants on the schema survive the transfer. What happens to ownership when the resource is
  destroyed is not documented; it is protected for that reason.

## Bringing existing objects under management (`scripts/gen_imports.py`)

For roles, warehouses, databases and schemas that already exist in the account:

1. Export from Snowsight as CSV: `SHOW ROLES` -> `roles.csv`, `SHOW WAREHOUSES` ->
   `warehouses.csv`, `SHOW DATABASES` -> `databases.csv`, `SHOW SCHEMAS IN ACCOUNT` ->
   `schemas.csv`, all in one folder.
2. `python3 scripts/gen_imports.py <folder> > imports.tf` (add `--only names.txt` to limit it
   to the names you list, one per line, schemas as `DB.SCHEMA`).
3. Put the file in the unit that owns those objects (roles -> rbac, warehouses -> warehouses,
   databases and schemas -> databases) and run `terragrunt plan`, then `plan_guard.py`.
4. After the import apply, the next plan should show no changes. If it does, the unit's
   inputs differ from Snowflake: change the inputs, not the account. Delete `imports.tf`
   once the import has been applied.

Limits: the generated addresses assume the input map keys are the UPPER CASE names (schemas
`"DB.SCHEMA"`). Users and grants are not covered because their import ids have more parts
and the format for provider 2.22 has not been verified; import one of each by hand first.
Tested only on sample CSV files, not on a real export or a real import.
