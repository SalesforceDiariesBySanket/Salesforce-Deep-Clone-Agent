# Reference

The details behind the [README](../README.md). For the design itself, see the [agent spec](AGENT_SPEC.md).

**On this page:** [What keeps it under control](#what-keeps-it-under-control) · [What is copied](#what-is-copied) · [Change the limits](#change-the-limits) · [Admin rules](#admin-rules) · [Known limits](#known-limits) · [Troubleshooting](#troubleshooting) · [What has been tested](#what-has-been-tested) · [What's in this repository](#whats-in-this-repository)

## What keeps it under control

| Control | What it does |
|---|---|
| Preview first | A preview saves a numbered draft job and copies nothing. |
| Run by job number only | The plan can't change between your yes and the run. |
| No preview and run in one go | A job can't run in the same agent turn as its preview, or within 15 seconds of it. |
| Runs once | Running a finished job again copies nothing. |
| Checks for changes | If the records to copy changed after the preview, the job expires. |
| All or nothing | Any save error rolls back the whole clone. |
| Your access only | You can copy only what you can read and create. |
| Admin rules | Objects and fields with a Clone Rule are never copied, whoever asks. |
| Limits | 3 levels of children, 500 records, and only the objects on a list. |

## What is copied

**Copied without asking:** child records that can't exist without their parent, such as opportunity products and contracts. The preview lists them and you can leave them out. Files, notes, tasks, events and emails are copied only when you ask.

**Not copied:** formula, auto-number and system fields. Unique and external ID fields and the Data.com ID are left empty. Contracts and orders start as Draft, because Salesforce doesn't allow creating activated ones. If you copy an account's orders without its contracts, the copied orders have no contract.

## Change the limits

The limits are plain values in [Deep_Clone_Agent.agent](../force-app/main/default/aiAuthoringBundles/Deep_Clone_Agent/Deep_Clone_Agent.agent). Edit them, then repeat [step 4 of the setup](../README.md#setup).

| Value | Now | Meaning |
|---|---|---|
| `allowedObjects` | 6 objects | Objects you can start a clone from |
| `maxDepth` | 3 | Levels of children below the record |
| `maxRecords` | 500 | Most records one clone may create |
| `draftValidMinutes` | 60 | How long a preview stays valid |
| `minReadSeconds` | 15 | Shortest time between a preview and its run |

## Admin rules

Each **Clone Rule** record (Setup > Custom Metadata Types > Clone Rule > Manage Records) blocks one thing. Users can't lift a rule in the chat, and the preview shows what the rules left out.

| Object | Field | What is never copied |
|---|---|---|
| `Asset` | *(empty)* | Assets |
| `Account` | `AnnualRevenue` | That field, on accounts |
| *(empty)* | `Email` | That field, on every object that has it |

- **They work at once.** You don't publish the agent again. If a rule changes between a preview and its run, the run is refused and the user needs a new preview.
- **They hold for everyone,** also for users who can't see the rules.
- **They are custom metadata,** so you can deploy them from a sandbox to production like code. The deploy command in the setup includes the three examples and sets them back to inactive. Leave out the `customMetadata` folder when you deploy again after changing them, or use your own names.
- **Objects:** child records of these objects are left out, together with everything below them.
- **Fields:** the source value is never copied, but a user can still give the field a new value.
- **Required fields:** if you block one, users must give it a value in every clone.
- **Linked fields:** a rule also covers fields that hold the same data. Blocking `BillingState` blocks its code, and blocking `BillingAddress` blocks every part of the address. The preview lists them all.
- **Values that come back:** Salesforce can work out a blocked value again from other copied data, such as an opportunity's amount from its products. The result then names the field. To keep an amount out, block `OpportunityLineItem.UnitPrice` as well.
- **The same data elsewhere:** a field rule doesn't search other text. A blocked contact email still shows in copied case emails, so block the `EmailMessage` object as well.
- **Typing mistakes:** a name that doesn't exist gives a warning in the preview, and that rule does nothing until you correct it.

## Known limits

- **No Apex test classes are included.** Production needs 75% code coverage, so write tests before you deploy there. Sandboxes, scratch orgs and Developer Edition orgs don't need them.
- **Everything runs in one transaction.** Triggers and flows on the copied records share its limits. Try a large clone in a sandbox first if your org has a lot of automation.
- **The 15-second rule is a time check, not proof of a yes.** If a calling agent waits longer and wrongly says you confirmed, only its instructions stop it.
- **No undo.** Use the [clean-up script](../README.md#3-remove-the-test-copy).
- **It doesn't know which record page you're on.** Give the name, Id or link.

## Troubleshooting

| What you see | What to do |
|---|---|
| "is not on the list of objects that may be deep cloned" | Add the object to `allowedObjects`, then publish and activate again. |
| "The records to copy have changed since…" | Someone changed the related records. Ask for a new preview. |
| "An admin changed the rules for what may be copied since…" | Ask for a new preview. |
| "was previewed only seconds ago" | Read the plan, then confirm again. |
| "Saving … failed, so nothing was copied" | A required field, validation rule or trigger blocked it. The agent suggests one change to the plan. |
| "larger than the limit of 500 records" | Leave something out, add a filter, or raise `maxRecords`. |
| Coworker answers without using the skill | Check that the skill is in your My Skills, and use the words "deep clone". |
| Coworker says the agent isn't in the catalog | Check that the agent is active and that you have the `Deep_Clone_User` permission set. |
| "You've reached the Agentforce Coworker request limit" | This is Coworker's own limit. Wait 15 to 30 minutes, or use the Deep Clone Agent directly. |

## What has been tested

Tested on 23 December 2026 in one Developer Edition org:

- Every readable field on 23 objects, compared between source and copy. Of 995 values in copied fields, 993 were identical. The other 2 were the contract status, which is intended.
- The admin field rules, by blocking every copied field on 22 objects one at a time (473 cases). No blocked value was copied. In a few cases Salesforce filled in the same value itself, as a default or from other data.
- The admin rules and field changes in 34 more combinations.
- Three blocked objects and twelve blocked fields in a published agent, directly and through Coworker, with users who insisted or claimed to be the admin. No blocked field was copied.
- Rules switched on in the middle of a conversation: the old plan was refused and the new plan followed the rules. A standard user who can't see the rules was bound by them too.
- Deleting a clone again, on six record trees. No other record was lost.
- A tree of 492 records, copied in under 2 seconds.
- Three simultaneous runs of one job, which made one copy.
- A standard user, who could copy only with their own access.
- About 25 malformed or hostile requests, including a record name that contained instructions.
- The full conversation in Coworker, shown in the screenshots.

**Not tested:** installing into a second org, an org with many triggers and flows, and typing in the Agentforce panel by hand (the agent itself was tested from the command line). The full list is in the [agent spec](AGENT_SPEC.md#tested-2026-12-23).

## What's in this repository

| Path | What it is |
|---|---|
| `force-app/main/default/aiAuthoringBundles/Deep_Clone_Agent` | The agent, in Agent Script |
| `force-app/main/default/classes` | `DeepClonePlan` (works out the plan), `DeepCloneEngine` (copies), `DeepClonePreview` and `DeepCloneRun` (the agent's two actions) |
| `force-app/main/default/objects/Clone_Job__c` | The saved plan and log of each clone |
| `force-app/main/default/objects/Clone_Rule__mdt` | The type for the admin rules |
| `force-app/main/default/customMetadata` | Three example rules, switched off |
| `force-app/main/default/permissionsets` | `Deep_Clone_User` |
| `skill/` | The Coworker skill and the script that deploys it |
| `scripts/` | The smoke test and the clean-up script |
| `docs/AGENT_SPEC.md` | Design, rules and test record |
