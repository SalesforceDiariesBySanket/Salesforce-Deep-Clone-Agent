# Reference

The details behind the [README](../README.md). For the design itself, see the [agent spec](AGENT_SPEC.md).

**On this page:** [What keeps it under control](#what-keeps-it-under-control) · [What is copied](#what-is-copied) · [Change the limits](#change-the-limits) · [Admin rules](#admin-rules) · [Large clones](#large-clones) · [Known limits](#known-limits) · [Troubleshooting](#troubleshooting) · [What has been tested](#what-has-been-tested) · [What's in this repository](#whats-in-this-repository)

## What keeps it under control

| Control | What it does |
|---|---|
| Preview first | A preview saves a numbered draft job and copies nothing. |
| Run by job number only | The plan can't change between your yes and the run. |
| No preview and run in one go | A job can't run in the same agent turn as its preview, or within 15 seconds of it. |
| Runs once | Running a finished job again copies nothing. |
| Checks for changes | If a record to copy was added, removed or edited after the preview, the job expires. |
| Warnings in the preview | Won deals, active duplicate rules, shared files, and records you have no access to. |
| All or nothing | Up to 500 records, any save error rolls back the whole clone. A larger clone deletes the records it made if it can't finish. |
| Your access only | You can copy only what you can read and create. |
| Admin rules | Objects and fields with a Clone Rule are never copied, whoever asks. |
| Limits | 3 levels of children, 5,000 records, and only the objects on a list. |

## What is copied

**Copied without asking:** child records that can't exist without their parent, such as opportunity products and contracts. The preview lists them and you can leave them out. Files, notes, tasks, events and emails are copied only when you ask.

**"Everything":** the related lists of the record itself that hold records, minus what you leave out. Lists further down are not included, apart from records that always come along. The preview names them, so you can add them.

**A condition includes the list:** "only the open opportunities" copies those opportunities. You don't have to ask for the list separately.

**Files are shared:** a copy shows the same files as the original. Changing a file changes it in both places.

**Not copied:** formula, auto-number and system fields. Unique and external ID fields and the Data.com ID are left empty. Contracts and orders start as Draft, because Salesforce doesn't allow creating activated ones. If you copy an account's orders without its contracts, the copied orders have no contract.

## Change the limits

The limits are plain values in [Deep_Clone_Agent.agent](../force-app/main/default/aiAuthoringBundles/Deep_Clone_Agent/Deep_Clone_Agent.agent). Edit them, then repeat [step 4 of the setup](../README.md#setup).

| Value | Now | Meaning |
|---|---|---|
| `allowedObjects` | 6 objects | Objects you can start a clone from |
| `maxDepth` | 3 | Levels of children below the record |
| `maxRecords` | 5000 | Most records one clone may create. More than 5,000 isn't possible |
| `backgroundAbove` | 500 | A clone with more records than this runs in the background |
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
- **Typing mistakes:** a rule with a wrong name does nothing until you correct it. If the rule names an object, the preview warns you. A field on its own gives **no** warning when it is misspelled, so preview one record that has the field and check that it is listed under the admin rules.
- **Clean-up:** the preview shows these warnings to everyone who clones, so fix or delete broken rules.

## Large clones

A clone with more than 500 records runs in the background. So does a smaller one that has very many related lists, or that you choose to run there because the automation is too heavy.

- **In parts:** up to 200 records at a time, each part with its own Salesforce limits. A part that breaks a limit is tried again with fewer records, down to one. A locked record is tried again up to three times.
- **Progress:** every part is saved together with its place in the job, so nothing is copied twice or forgotten. The clone job shows the status `Running`.
- **Links between records** are completed at the end, when all copies exist.
- **When it can't finish:** the status becomes `Undoing`, the records it made are deleted, and then it becomes `Failed` with the reason. This works even if you aren't allowed to delete such records yourself. Deleted records go to the Recycle Bin. If some can't be deleted, the job lists their Ids in **Created Ids**.
- **When it stops,** for example because an admin aborted it in Setup: ask the agent for the job number. After 10 minutes without progress, asking starts it again where it stopped.
- **Edits while it runs:** a record edited before its turn is copied with the newer values, and the result says so. If a record is deleted before its turn, the clone is undone.

## Known limits

- **Automation shares the limits of the copy.** Up to 500 records are copied in one transaction, so heavy triggers and flows can break its 100-query limit. Then nothing is saved and you can run the same plan in the background.
- **A single record can be too heavy.** If the automation breaks a limit for one record alone, the background can't help either.
- **A background clone is not one transaction.** People and reports can see the unfinished copy, and messages that automation has sent can't be taken back.
- **At most 5,000 records per clone.**
- **The hidden-records warning is a help, not a guarantee.** It covers the related lists in the plan. It says that something is hidden, never which records or how many.
- **The Apex tests need** the Contract and Order objects and can fail in an org with its own required fields or validation rules on accounts, contacts, opportunities, cases, contracts or orders. If that happens, add the missing values in `DeepCloneTestData`.
- **The 15-second rule is a time check, not proof of a yes.** If a calling agent waits longer and wrongly says you confirmed, only its instructions stop it.
- **No undo.** Use the [clean-up script](../README.md#4-remove-the-test-copy).
- **It doesn't know which record page you're on.** Give the name, Id or link.

## Troubleshooting

| What you see | What to do |
|---|---|
| "is not on the list of objects that may be deep cloned" | Add the object to `allowedObjects`, then publish and activate again. |
| "The records to copy have changed since…" | A record was added, removed or edited after the preview. Ask for a new preview. |
| "You do not have access to some records under…" | Those records are left out. For a complete copy, someone with access to all of them has to run the clone. |
| "An admin changed the rules for what may be copied since…" | Ask for a new preview. |
| "was previewed only seconds ago" | Read the plan, then confirm again. |
| "Saving … failed" | A required field, validation rule or trigger blocked it, and nothing was copied. The agent suggests one change to the plan. |
| "Too many SOQL queries" or "CPU time limit" | The automation in your org does too much work for this many records at once. Nothing was copied. Let the agent run the same job in the background. |
| A job stays `Running` | Ask the agent for the job number. After 10 minutes without progress it starts again where it stopped. |
| A deployment of these classes is refused because of pending Apex jobs | A background clone is running. Wait until it is done, then deploy again. |
| "this ID value isn't valid for the user" with `RecordTypeId` | You may not use the record type of the source. Say "leave the record type empty" or name one you can use. |
| "larger than the limit of 5000 records" | Leave something out, add a filter, or raise `maxRecords`. |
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

Tested again on 24 December 2026, with most of the points above repeated and these added:

- Temporary triggers and a validation rule on four objects: automation that changes fields, adds records, runs extra queries, blocks the save, or breaks a Salesforce limit. The clone worked, or it failed with a clear reason and copied nothing.
- 57 rules at once, most of them badly written.
- A standard user with another language, a record type they may not use, and records of an inactive owner.
- Five simultaneous runs of one job, which made one copy.
- Requests in English, Spanish and Hinglish, with typing mistakes, and requests for two records at once.

Added in version 10, also on 24 December 2026:

- 56 Apex tests, 90% coverage. A production-style deployment, checked but not installed, passed with no coverage warnings.
- Records edited between the preview and the run. The run was refused and nothing was copied.
- Ten tricky requests, such as "everything except cases". Nine gave the right plan at once. The tenth asked for deals "owned by nobody", which Salesforce doesn't allow, and was refused with the reason.
- The field comparison, the 473 field rules and the combinations again, with the same results.

Added in version 11, also on 24 December 2026:

- A clone of 2,501 records in the background, under 2 minutes. Every record was compared: no wrong field, no missing record, and all 2,199 links between records pointed at the copies.
- 4,402 records as two copies in one job. Each copy was compared in the same way.
- A trigger with three queries per contact. The normal run broke the limit and saved nothing. The background run broke it once, went on with smaller parts and finished.
- A trigger that blocked one contact in the middle of a large clone. Every record made before it was deleted again. The same with a failure at the very end, when 200 copied cases were already linked to copied contacts.
- A background clone aborted in the middle and started again by asking for the job. Nothing was missing or doubled.
- A large and a heavy clone in conversations with the agent, and a large one through Coworker.
- 74 Apex tests, 92% coverage, and all earlier copy tests again with the same results.

**Not tested:** installing into a second org, an org with many real triggers and flows, and typing in the Agentforce panel by hand (the agent itself was tested from the command line). The full list is in the [agent spec](AGENT_SPEC.md#tested-2026-12-23).

## What's in this repository

| Path | What it is |
|---|---|
| `force-app/main/default/aiAuthoringBundles/Deep_Clone_Agent` | The agent, in Agent Script |
| `force-app/main/default/classes` | `DeepClonePlan` (works out the plan), `DeepCloneEngine` (copies), `DeepCloneBackground` (copies large plans in parts), `DeepClonePreview` and `DeepCloneRun` (the agent's two actions), and their tests |
| `force-app/main/default/objects/Clone_Job__c` | The saved plan and log of each clone |
| `force-app/main/default/objects/Clone_Rule__mdt` | The type for the admin rules |
| `force-app/main/default/customMetadata` | Three example rules, switched off |
| `force-app/main/default/notificationtypes` | The notification for a finished background clone |
| `force-app/main/default/permissionsets` | `Deep_Clone_User` |
| `skill/` | The Coworker skill and the script that deploys it |
| `scripts/` | The smoke test and the clean-up script |
| `docs/AGENT_SPEC.md` | Design, rules and test record |
