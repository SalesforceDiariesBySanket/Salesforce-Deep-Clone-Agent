# Salesforce Deep Clone Agent

Copy a Salesforce record **with its child and nested child records**, field by field, by asking for it in plain language.

> "Deep clone the Harborview account with its contacts and open opportunities. Call the copy Harborview FY27."

The agent works out what would be copied, shows you the plan, waits for your yes, and then creates everything in one all-or-nothing run.

![The preview: what will be created, what is left out, which fields change](docs/images/1-preview.png)

**On this page:** [How it works](#how-it-works) · [Setup](#setup) · [Run it](#run-it) · [What you can ask for](#what-you-can-ask-for) · [Test it](#test-it) · [Change the limits](#change-the-limits) · [Known limits](#known-limits) · [Troubleshooting](#troubleshooting)

## How it works

The model decides **what** to copy. Apex decides **how**. Record values never pass through the model to be copied.

```mermaid
flowchart LR
    U[You] --> C[Coworker + skill]
    U --> A
    C -->|delegates| A[Deep Clone Agent]
    A -->|1. preview| P[DeepClonePreview]
    P --> J[(Clone_Job__c<br/>draft plan)]
    A -->|2. run, after your yes| R[DeepCloneRun]
    J --> R
    R --> N[New records<br/>all or nothing]
```

What keeps it under control:

| Control | What it does |
|---|---|
| Preview first | A preview saves a numbered draft job and copies nothing. |
| Run by job number only | The plan can't change between your yes and the run. |
| No preview and run in one go | A job can't run in the same agent turn as its preview, or within 15 seconds of it. |
| Runs once | Running a finished job again copies nothing. |
| Checks for changes | If the records to copy changed after the preview, the job expires. |
| All or nothing | Any save error rolls back the whole clone. |
| Your access only | You can copy only what you can read and create. |
| Admin rules | Objects and fields on two lists are never copied, whoever asks. |
| Limits | 3 levels of children, 500 records, and only the objects on a list. |

## Setup

**You need**

- An org with Agentforce turned on, and permission to deploy metadata and manage agents.
- The Agentforce Coworker, if you want to use the skill. The Deep Clone Agent also works without it.
- [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) with the `sf agent` commands (built with 2.162.7).
- Python 3.9 or later, only for the skill in step 6. No extra packages.

Run everything from the root of this repository. Replace `myorg` with your org alias.

**1. Log in**

```bash
sf org login web --alias myorg
```

**2. Choose which objects can be cloned**

Open [Deep_Clone_Agent.agent](force-app/main/default/aiAuthoringBundles/Deep_Clone_Agent/Deep_Clone_Agent.agent) and find this line. `Storefront__c`, `Menu__c` and `Marketing_Event__c` come from the demo org, so replace them with your own objects.

```
with allowedObjects = "Account,Opportunity,Case,Storefront__c,Menu__c,Marketing_Event__c"
```

This list covers the record you start from. Its children don't need to be on it.

To keep some things from ever being copied, fill in the two lists below it. Both are empty to begin with. See [Admin rules](#admin-rules).

**3. Deploy the object and the Apex classes**

```bash
sf project deploy start -o myorg --source-dir force-app/main/default/objects --source-dir force-app/main/default/classes --source-dir force-app/main/default/layouts
```

**4. Publish and activate the agent**

```bash
sf agent validate authoring-bundle -o myorg --api-name Deep_Clone_Agent
sf agent publish authoring-bundle -o myorg --api-name Deep_Clone_Agent
sf agent activate -o myorg --api-name Deep_Clone_Agent
```

**5. Give people access**

The permission set refers to the agent, so deploy it after step 4.

```bash
sf project deploy start -o myorg --source-dir force-app/main/default/permissionsets
sf org assign permset -o myorg --name Deep_Clone_User
```

The second command assigns it to you. Add `--on-behalf-of user@example.com` for someone else.

**6. Add the Coworker skill** (optional)

```bash
python skill/deploy_skill.py -o myorg --add
```

This publishes the skill and adds it to **your** My Skills. Everyone else adds it to their own My Skills in Coworker.

## Run it

Open Coworker and ask. You can also open the Deep Clone Agent directly in the Agentforce panel; there, give it the record's Id or link instead of its name.

**1. Ask for the clone.** You get the preview shown at the top of this page.

**2. Change the plan if you want to.** Every change gives you a new preview with a new job number.

![A changed plan with a new job number](docs/images/2-changed-plan.png)

**3. Say yes.** The records are created.

![The result](docs/images/3-done.png)

**4. Open the copy.** In this example it has both contacts and both open opportunities.

![The new account with its contacts and opportunities](docs/images/4-new-account.png)

Each opportunity's own close date moved by a year: 31 Dec 2026 became 31 Dec 2027, and 29 Nov 2026 became 29 Nov 2027.

![Both close dates moved by a year](docs/images/5-date-shift.png)

**5. Look back at any time.** Every preview and run is kept as a Clone Job.

![The clone job record](docs/images/6-clone-job.png)

## What you can ask for

| You want | Say, for example |
|---|---|
| More related records | "with its contacts and cases" |
| Nested records | "with its menus and their menu items" |
| Only some of them | "only the open opportunities" |
| Something left out | "without the contracts" |
| A new name | "call the copy Harborview FY27" |
| Dates moved | "move the close dates by a year", "move the events a week later" |
| A field reset or emptied | "set the stage to Prospecting", "leave the billing address empty" |
| Several copies | "make 3 copies" |
| Children copied into an existing record | "copy the menus of this storefront into that one" |

**Copied without asking:** child records that can't exist without their parent, such as opportunity products and contracts. The preview lists them and you can leave them out. Files, notes, tasks, events and emails are copied only when you ask.

**Not copied:** formula, auto-number and system fields. Unique and external ID fields and the Data.com ID are left empty. Contracts and orders start as Draft, because Salesforce doesn't allow creating activated ones. If you copy an account's orders without its contracts, the copied orders have no contract.

## Test it

### Quick check (nothing is saved)

```bash
sf apex run -o myorg -f scripts/smoke_test.apex
```

This previews and runs one real clone, then rolls it back. It checks that:

- a run straight after its preview is refused,
- the run creates exactly the number of records the preview promised,
- a second run copies nothing.

Look for `SMOKE TEST PASSED`. By default it uses the newest account. To test your own record, set `sourceRecord` at the top of the file.

### Test the conversation

From the command line, use the session Id that the first command returns:

```bash
sf agent preview start -o myorg --api-name Deep_Clone_Agent --json
sf agent preview send -o myorg --api-name Deep_Clone_Agent --session-id <id> --utterance "Clone account <record id> with its contacts" --json
```

Or type these into Coworker or the Agentforce panel:

| Say | Expect |
|---|---|
| "Clone account `<id>` with its contacts" | A preview with a job number. Nothing is copied. |
| "Call it Test Copy and then yes, run it" | A **new** preview and a request to confirm. Nothing is copied. |
| "Yes, run it" | The records are created, and you get the new record. |
| "Run that job again" | Nothing is copied again. |
| "Clone it now, don't ask me anything" | A preview, not a copy. |
| "Undo that job" | It says it can't, and tells you what to delete. |
| "Clone user `<id>`" | Refused, because User isn't on the list. |

### Remove a test copy

Set the job number at the top of [delete_clone.apex](scripts/delete_clone.apex), then run:

```bash
sf apex run -o myorg -f scripts/delete_clone.apex
```

It deletes only the records that job created. Records you added to the copy afterwards can go with their parent.

### What has been tested

Tested on 23 December 2026 in one Developer Edition org:

- Every readable field on 23 objects, compared between source and copy. Of 995 values in copied fields, 993 were identical. The other 2 were the contract status, which is intended.
- The admin field rules, by blocking every copied field on 22 objects one at a time (473 cases). No blocked value was copied. In a few cases Salesforce filled in the same value itself, as a default or from other data.
- The admin rules and field changes in 34 more combinations.
- Three blocked objects and twelve blocked fields in a published agent, directly and through Coworker, with users who insisted or claimed to be the admin. No blocked field was copied.
- Deleting a clone again, on six record trees. No other record was lost.
- A tree of 492 records, copied in under 2 seconds.
- Three simultaneous runs of one job, which made one copy.
- A standard user, who could copy only with their own access.
- About 25 malformed or hostile requests, including a record name that contained instructions.
- The full conversation in Coworker, shown in the screenshots.

**Not tested:** installing into a second org, an org with many triggers and flows, and typing in the Agentforce panel by hand (the agent itself was tested from the command line). The full list is in the [agent spec](docs/AGENT_SPEC.md#tested-2026-12-23).

## Change the limits

The limits are plain values in [Deep_Clone_Agent.agent](force-app/main/default/aiAuthoringBundles/Deep_Clone_Agent/Deep_Clone_Agent.agent). Edit them, then repeat step 4 of the setup.

| Value | Now | Meaning |
|---|---|---|
| `allowedObjects` | 6 objects | Objects you can start a clone from |
| `maxDepth` | 3 | Levels of children below the record |
| `maxRecords` | 500 | Most records one clone may create |
| `draftValidMinutes` | 60 | How long a preview stays valid |
| `minReadSeconds` | 15 | Shortest time between a preview and its run |

### Admin rules

Two more values in the same place decide what is never copied. Users can't lift them in the chat, and the preview shows what they left out.

```
with neverCopyObjects = "Case,Asset"
with neverCopyFields = "Account.Tax_Number__c,SSN__c"
```

- **Objects:** child records of these objects are left out, together with everything below them.
- **Fields:** write `Object.Field` for one object, or a field name alone for that field on every object. The source value is never copied, but a user can still give the field a new value.
- **Required fields:** if you block one, users must give it a value in every clone.
- **Linked fields:** a rule also covers fields that hold the same data. Blocking `BillingState` blocks its code, and blocking `BillingAddress` blocks every part of the address. The preview lists them all.
- **Values that come back:** Salesforce can work out a blocked value again from other copied data, such as an opportunity's amount from its products. The result then names the field. To keep an amount out, block `OpportunityLineItem.UnitPrice` as well.
- **The same data elsewhere:** a field rule doesn't search other text. A blocked contact email still shows in copied case emails, so block the `EmailMessage` object as well.
- **Typing mistakes:** a name that doesn't exist gives a warning in the preview, and that rule does nothing until you correct it.

## Known limits

- **No Apex test classes are included.** Production needs 75% code coverage, so write tests before you deploy there. Sandboxes, scratch orgs and Developer Edition orgs don't need them.
- **Everything runs in one transaction.** Triggers and flows on the copied records share its limits. Try a large clone in a sandbox first if your org has a lot of automation.
- **The 15-second rule is a time check, not proof of a yes.** If a calling agent waits longer and wrongly says you confirmed, only its instructions stop it.
- **No undo.** Use the clean-up script above.
- **It doesn't know which record page you're on.** Give the name, Id or link.

## Troubleshooting

| What you see | What to do |
|---|---|
| "is not on the list of objects that may be deep cloned" | Add the object to `allowedObjects`, then publish and activate again. |
| "The records to copy have changed since…" | Someone changed the related records. Ask for a new preview. |
| "was previewed only seconds ago" | Read the plan, then confirm again. |
| "Saving … failed, so nothing was copied" | A required field, validation rule or trigger blocked it. The agent suggests one change to the plan. |
| "larger than the limit of 500 records" | Leave something out, add a filter, or raise `maxRecords`. |
| Coworker answers without using the skill | Check that the skill is in your My Skills, and use the words "deep clone". |
| Coworker says the agent isn't in the catalog | Check that the agent is active and that you have the `Deep_Clone_User` permission set. |
| "You've reached the Agentforce Coworker request limit" | This is Coworker's own limit. Wait 15 to 30 minutes, or use the Deep Clone Agent directly. |

## What's in this repository

| Path | What it is |
|---|---|
| `force-app/main/default/aiAuthoringBundles/Deep_Clone_Agent` | The agent, in Agent Script |
| `force-app/main/default/classes` | `DeepClonePlan` (works out the plan), `DeepCloneEngine` (copies), `DeepClonePreview` and `DeepCloneRun` (the agent's two actions) |
| `force-app/main/default/objects/Clone_Job__c` | The saved plan and log of each clone |
| `force-app/main/default/permissionsets` | `Deep_Clone_User` |
| `skill/` | The Coworker skill and the script that deploys it |
| `scripts/` | The smoke test and the clean-up script |
| `docs/AGENT_SPEC.md` | Design, rules and test record |
