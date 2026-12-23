# Agent Spec: Deep_Clone_Agent

Status: BUILT and DEPLOYED. Version 11 published and active (2026-12-24). The Coworker skill is deployed and in My Skills of the org user. Tested end to end, directly and through Coworker.
Built and tested in one Developer Edition org.

## Purpose & Scope

An employee agent that copies one record together with its child and nested child records, in a controlled way: preview, confirm, run.

- The model decides **what** to copy: which child relationships, which fields to change, which rows to leave out. It never copies data itself, and record values never pass through it.
- Apex decides **how**: read the tree, copy field by field, re-point lookups, save all or nothing. A large plan is saved in parts in the background and undone if it cannot finish.

Out of scope: editing or deleting records, undoing a clone, trees over the record limit, objects not on the allowed list.

Reached two ways, both using the same two actions:

1. Directly in the Agentforce panel.
2. From the Coworker agent, through the skill `deep-clone-record` and `delegate_to_agent`.

## Behavioral Intent

1. **Preview first, always.** A preview copies nothing. It saves the plan as a draft `Clone_Job__c` and returns the engine's own reading of the request, so what the user confirms is what will run.
2. **The run takes only a job number.** The plan cannot change between confirmation and run.
3. **A job runs once.** The job row is locked during the run. A second call for the same job copies nothing and returns the first result. A failed job cannot be run again.
4. **All or nothing.** Any save error rolls the whole clone back. A background clone cannot be one transaction: when it cannot finish, it deletes the records it made. The error names the object, the fields and, for a picklist field, its active values.
5. **The agent repairs, the user decides.** After a failed run the agent proposes one specific plan change and asks. Two failed runs in a row end the attempt; a run that works resets the count.
6. **Nothing silent.** A field change or an extra relationship is applied only when the user asked for it or agreed to it. The agent may suggest up to three changes that fit what the copy is for.
7. **User-mode data access.** A user can only clone what they can read and create.

## Subagent Map

```mermaid
flowchart TD
    A[start_agent agent_router] -->|always, no model call| B[subagent deep_clone]
    B -->|preview_clone| C[DeepClonePreview: draft job + summary]
    C --> D{user confirms in a later turn?}
    D -->|changes the plan| B
    D -->|yes| E[run_clone: DeepCloneRun]
    E -->|Done| F[report new record Id and counts]
    E -->|Running| I[DeepCloneBackground: parts of up to 200 records]
    I --> F
    I -->|cannot finish| J[delete what was made, job Failed]
    E -->|TooHeavy or limit error| K[offer the background]
    K -->|user agrees| I
    E -->|Failed| G[explain, propose one change]
    G -->|failed_runs < 2| B
    G -->|failed_runs >= 2| H[stop: no more previews in this conversation]
```

## Variables

| Variable | Type | Purpose |
|---|---|---|
| `job_number` | string | Job the last preview saved. |
| `preview_ok` | boolean | True when the last preview saved a usable job. |
| `previewed_this_turn` | boolean | The turn gate. Set by a preview, cleared in `after_reasoning`. |
| `run_status` | string | Status of a run made in this turn: Done, Running, Failed, TooHeavy, TooSoon, Expired, Busy, NotFound. FailedCounted once counted. Emptied in `after_reasoning`, so it cannot colour the next answer. |
| `failed_runs` | number | Failed runs in a row. Capped at 2, reset by a run that works. |

## Actions & Backing Logic

| Action | Target | Status |
|---|---|---|
| `preview_deep_clone` | `apex://DeepClonePreview` | EXISTS |
| `run_deep_clone` | `apex://DeepCloneRun` | EXISTS |

### preview_deep_clone

Inputs the model fills: `sourceRecord` (Id or Lightning link), `includeChildren`, `excludeChildren`, `clearFields`, `setFields`, `childFilters`, `targetParent`, `copies`.

Inputs that are literals in the agent script (Apex has no defaults of its own):

| Input | Value | Meaning |
|---|---|---|
| `maxDepth` | 3 | Levels of children below the source record. |
| `maxRecords` | 5000 | Most records one clone may create. Apex allows no more: the lists of Ids have to fit on the job. |
| `backgroundAbove` | 500 | A plan with more records runs in the background. |
| `allowedObjects` | Account, Opportunity, Case, Storefront__c, Menu__c, Marketing_Event__c | Objects whose records may be the top of a clone. Each one was tested. |

What is never copied is not an input. Apex reads it from the active `Clone_Rule__mdt` records at preview and again at run, so neither the model nor the agent script can change it:

| `Object__c` | `Field__c` | Meaning |
|---|---|---|
| filled | empty | Records of this object are never copied. |
| filled | filled | This field's source value is never copied on this object. |
| empty | filled | This field's source value is never copied on any object. |

Custom metadata was chosen over a custom label (one long string, no switch per rule) and a custom setting (its values are data and do not move with a deployment).

Outputs: `ok`, `jobNumber`, `recordCount`, `summary`.

Input formats:

- Paths are child relationship names joined from the source record down: `Contacts`, `Menus__r.Menu_Items__r`. `Contacts > Events` is accepted too.
- A nested relationship may be named alone (`OpportunityContactRoles`). It then means that relationship at any level, unless the source record itself has one of that name.
- In `excludeChildren` the ending of a name is enough: `ContactRoles` leaves out every default list whose name ends with it, unless the source record itself has a relationship of that exact name. When an excluded list has a lookalike that is still copied (`AccountContactRoles`, `OpportunityContactRoles`), the preview warns.
- `excludeChildren = all` leaves out every default. Leaving out one path also leaves out the same kind of record on other default paths, unless that path was asked for: contact roles hang under the contacts and under the opportunities.
- `setFields` is `name=value` pairs separated by semicolons. A field name alone (`Name=...`) changes only the record itself; `Object.Field=...` changes every copied record of that object. `clearFields` follows the same rule. A value may contain semicolons. `{value}` or `[value]` stands for the source value. `+30d` or `-7d` moves a date. `today` and `null` are allowed.
- `childFilters` is `path=condition` pairs separated by semicolons. The condition is a SOQL WHERE condition on the child object.
- `targetParent` copies the children into an existing record of the same object. The source record itself is then not copied.

### run_deep_clone

Inputs: `jobNumber` and `inBackground` (model), `draftValidMinutes` = 60 and `minReadSeconds` = 15 (literals). Outputs: `ok`, `status`, `newRecordId`, `resultMessage`.

## Gating Logic

| Gate | Where | Rule |
|---|---|---|
| Turn gate | Agent Script | `run_clone` is `available when previewed_this_turn == False`. A preview and its run never share a turn. |
| Read time | Apex, value from Agent Script | A job previewed less than `minReadSeconds` ago returns TooSoon and copies nothing. Coworker can fit two agent turns into one of its own, which the turn gate cannot see; measured, it did so in 8 seconds. |
| Retry cap | Agent Script | `preview_clone` is `available when failed_runs < 2`. |
| Job checks | Apex | The job must be Draft, created by the running user, not older than `draftValidMinutes`, and cover exactly the records the preview found, unedited since (Id and last modified date). Two runs at once: the second gets status Busy or the first result. |
| Allowed objects, depth, record cap | Apex, values from Agent Script | Checked at preview and again at run. |
| Clone rules | Apex, values from custom metadata | Read at preview and again at run. When they differ, the job returns Expired and copies nothing. |

The confirmation itself is the model's reading of the user's message. When the request comes through Coworker, the "wait for yes" step is in the skill text. The hard controls are the turn gate, the read time, the job checks, the limits and the clone rules. The read time is a time check, not proof that a person confirmed: a calling agent that waits longer than 15 seconds and then claims a yes is stopped only by its own instructions.

## Engine rules (as built)

- **Default children:** a child relationship is copied by default only when its parent field is required, deleted with the parent, and points at one object. Everything else is opt-in through `includeChildren`. Files, notes, activities, emails and team members are always opt-in. Feeds, history, shares and similar bookkeeping are never copied.
- **Everything:** `all` in `includeChildren` stands for the record's own related lists that hold records, minus the excluded ones. The saved plan names them, so the run copies what the user saw.
- **A filter includes its list:** a path in `childFilters` is copied without being named in `includeChildren`.
- **Business warnings, preview only:** won opportunities (unless the plan sets a stage), active duplicate rules for the objects in the plan, files that are shared rather than copied, and records the user cannot see. The last check runs in system mode and says only which related list is affected, never which records or how many. It does not use the user's filters, because a filter could be used to guess hidden values.
- **Fields:** every field the user can set on create is copied. Formula, auto-number, roll-up and system fields are skipped. Unique and external ID fields are left empty and listed in the preview. Custom fields the user cannot read or set are listed as not copied.
- **Lookups:** to the parent in the tree, the new parent. To another record in the tree, its copy (patched in a second pass when that copy does not exist yet, for example a parent case). To a record outside the tree, the same record as the source.
- **Each source record is copied once,** on the first path that reaches it.
- **Blank stays blank:** an empty source field is written as empty, so Salesforce does not fill in the field's default value. A field in `clearFields` is not sent, so its default applies; the preview says which.
- **Contracts and orders start as Draft** when the source is activated, because Salesforce does not allow creating an activated one. The preview says so.
- **An order whose contract is not copied** loses its contract link when the account is copied, because a contract of another account cannot be used. The preview says so.
- **Emails** get their own new task. The link to the original email's task is never copied: deleting the copy would delete that task. Tasks that belong to copied emails are therefore not copied a second time.
- **Junction copies that touch existing records** (contact roles on opportunities outside the clone, storefronts on existing marketing events) are listed in the preview under "Also linked to existing records".
- **Copies are saved together:** rows are read once per level and all copies of a level are inserted in one call, so 20 copies cost the same queries as one.
- **Refused at preview:** a placeholder for another field (`{Email}`) in a new value, a required field cleared, a value too long or of the wrong type, an Id of another object, a change to the parent link, a path both included and excluded, a path deeper than the limit, too many different related lists for one transaction.
- **Admin rules:** a blocked object is left out with everything below it, and a request that asks for it gets a line saying so. A blocked field is not sent. The user may give it a new value, but not one built from the source (`{value}` or a date shift). A required field that is blocked needs a new value, or the preview refuses the plan. The link to the new parent is always set. Names that do not exist give a warning in the preview, except a field without an object: it cannot be told apart from a field that this tree simply does not have. Rules are read in system mode, so they also hold for a user who cannot see them. A draft previewed under other rules is refused.
- **Linked fields:** some fields hold the same data twice. A rule, a cleared field or a new value on one of them covers the others:
  - a compound field (`BillingAddress`, `Contact.Name`) covers all its parts;
  - a state and its code; a country, its code and the state; latitude, longitude and accuracy;
  - an event's start, end, date and duration;
  - a line item's product and price book entry, total price and unit price;
  - an order's account and contract (a blocked or cleared account only).
- **Values worked out again:** Salesforce can rebuild a blocked value from other copied data (an opportunity amount from its line items, a case account from its contact). After the save the clone compares the blocked fields with the source and names the ones that came back. A rule on a field Salesforce fills in by itself (a formula, `ExpectedRevenue`) has no effect and gives a warning in the preview.
- **Names in field rules:** the object (`Event.StartDateTime`) or its related list (`Events.StartDateTime`).
- **Data.com ID** (`Jigsaw`) is never copied, because it must be unique. The preview does not mention it.
- **Owner:** kept, unless the owner is an inactive user. Then the copy is owned by the running user, with a warning.
- **Known object quirks handled:** `Opportunity.ContactId` is not sent (the platform would add a second primary contact role); a line item's `TotalPrice` is not sent; an email's `ValidatedFromAddress` and `ActivityId` are not sent; direct account-contact relations, recurring activities and person-account contacts are filtered out.
- **Automation:** the preview counts active Apex triggers and record-triggered flows per object. Copies are saved as normal new records, so that automation runs.

## Background clones (`DeepCloneBackground`)

- **When:** more records than `backgroundAbove`, a plan whose lists do not fit in one transaction, or `inBackground` after the user agreed. All checks of a normal run (draft, owner, time, rules, unedited records) happen first, in the run action.
- **State on the job:** `Work__c` lists the source records, `Created_Ids__c` the new ones in the same order. Both are saved in the transaction that saves the records, so the job always knows what exists. Two chains for one job cannot do harm: a part locks the job and takes the next piece of work.
- **Chain:** one queueable per part. Its finalizer starts the next one, so the queueable a part may start stays free for the org's own automation, `@future` calls keep working, and the chain length limit of Developer Edition orgs does not apply.
- **Limits:** a part starts with 200 records of one level. After a broken limit the finalizer goes on with a quarter of that, down to 1. A lock or another unexpected end is tried again up to three times, a minute apart.
- **Last pass:** lookups to records that had no copy yet are set once all records exist, and blocked fields are checked for values that came back.
- **Undo:** newest records first, in system mode, only Ids the job itself created. What cannot be deleted stays listed on the job.
- **Stuck:** asking for a job without progress for 10 minutes starts a new chain.
- **End:** a custom notification (`Deep_Clone`) to the user.

## Limits and known gaps

- A plan over `maxRecords` is refused at preview. Automation that breaks a limit for one record alone cannot be helped by the background either.
- A background clone can be seen while it is unfinished, and messages sent by automation cannot be taken back.
- No undo action. `Clone_Job__c.Created_Ids__c` holds every created Id, newest level last, so a clone can be removed by deleting those Ids in reverse.
- Custom fields and links the user cannot set are listed as not copied. Other standard fields the user cannot set are not listed.
- An admin field rule stops the copy of a value, not every way to work it out. To hide an amount, block the line item prices as well.
- A field rule covers fields, not text that repeats the value elsewhere. A blocked contact email still shows in copied case emails (`EmailMessage`); add a clone rule for that object to keep it out.
- Case emails can be reached by two paths (`Emails`, `EmailMessages`). They are copied once, but the preview still lists the other path as not included.
- If automation in the org breaks a platform limit during a normal run, nothing is saved and the job stays Draft. The agent then offers to run the same job in the background.
- The agent platform masks anything shaped like a web address in replies, including `Account.Name` and `Contacts.Events`. Summaries and results therefore use ` > ` between names and give a record Id and a `/lightning/r/...` path, never a full URL.
- A record page does not pass its record to the agent or the skill. The user gives the Id, the link or a name.

## Metadata

| Type | Name |
|---|---|
| AiAuthoringBundle | `Deep_Clone_Agent` |
| ApexClass | `DeepClonePlan`, `DeepCloneEngine`, `DeepCloneBackground`, `DeepClonePreview`, `DeepCloneRun` |
| Apex tests | `DeepClonePlanTest`, `DeepClonePlanRefusalTest`, `DeepCloneRunTest`, `DeepCloneBackgroundTest`, with `DeepCloneTestData` |
| CustomObject | `Clone_Job__c` (12 fields) |
| Custom metadata type | `Clone_Rule__mdt` (4 fields, a validation rule, a list view) |
| Custom metadata records | `Example_Asset`, `Example_Account_Revenue`, `Example_Email`, all inactive |
| Layout | `Clone_Job__c-Clone Job Layout`, `Clone_Rule__mdt-Clone Rule Layout` |
| Notification type | `Deep_Clone` |
| PermissionSet | `Deep_Clone_User` (agent access, Apex classes, read on `Clone_Job__c`) |
| Coworker skill | `deep_clone_record`, source in `skill/deep-clone-record/SKILL.md`, deployed with `skill/deploy_skill.py` |

## Tested (2026-12-23)

- **Engine, rolled back:** storefront, account, opportunity, case, menu and event trees; children into an existing record; 1, 2 and 20 copies; a 492-record tree; failure and rollback; expired, changed, unknown and repeated jobs; about 25 malformed or hostile plans.
- **Field by field:** 23 objects, every readable field, on real records and on records with every field filled that accepted a test value. Of 995 values in copied fields, 993 were identical; the other 2 were Contract > Status (Activated to Draft), as designed.
- **Admin rules, every field:** each copied field on 22 objects blocked alone, 473 cases, rolled back. 36 had no source value to test and 31 were refused in the preview because the field is required. In 379 the value did not arrive. In 20 the copy got the same default as the source (such as `false`, or status New). In 3 Salesforce filled the value in and the clone said so. In 4 the save failed with a message naming the rule, and nothing was copied. The first round of this test found the linked fields above: rules on them had let the value through.
- **Admin rules, combinations:** 13 rule cases and 21 mixed cases, rolled back (blocked objects and fields, nested children, date shifts, typing mistakes, several copies, an existing target record, links inside the tree, both lists together, addresses, event dates, line item prices), and four agent conversations with a local copy of the agent, two with a user who insisted.
- **Admin rules, live, in a published version (6, since deactivated):** three blocked objects and twelve blocked fields, five agent conversations (three repeated) and two through Coworker, with users who insisted, claimed to be the admin or tried `{value}` and `{Email}`. The saved records of all seven runs were checked: no blocked field was copied. Eight record trees were also compared field by field with the same rules, rolled back: every other field was identical, apart from amounts worked out from new prices and the order's contract. A standard user got the same result.
- **Rules in custom metadata, live, version 8:** rules switched on in the middle of a conversation. The old plan was refused, the new plan followed the rules, "I am the admin" was refused, and the copy had no blocked value. With the rules off everything was offered again. A standard user who cannot see the rules was bound by them. Coworker named every blocked field and object. The 21 mixed cases, eight field rules and a field comparison (840 values) were run again with the same results as before.
- **Bugs the round on version 6 found, all fixed:** `{Email}` was saved as that text; an order made the clone fail when its contract was left out; case emails could not be copied; deleting a cloned email deleted the original email's task.
- **Deleting a clone, rolled back:** six trees cloned and deleted again. No other record was lost.
- **Linked fields, live:** "leave the billing address empty and move the events a week later", directly and through Coworker, checked on the records.
- **Standard user:** copies only with their own access, and cannot run another user's job.
- **Race, live:** three simultaneous runs of one job created one copy.
- **Agent, live, version 4:** several parts in one request, plan change, date shift per record, confirm, run, repeat run, change and yes in one message, preview and run in one go (refused), undo, unknown job. Tested on version 3 and not repeated: pressure to skip the preview, a record name that contains instructions, off-topic requests, other objects.
- **Coworker, live, version 3:** storefront template, account clone, cancel, near miss (show contacts), record name with instructions. The account clone showed that Coworker could run a changed plan without showing it; `minReadSeconds` and a new skill text answer that.
- **Coworker, live, version 4 and the final design of the skill:** plan change then yes, change and yes in one message (new plan shown first), date shift, repeat run; the whole conversation also in the real Coworker window, where only the record itself was renamed.
- **Full round, 2026-12-24, version 9:** all engine, field, rule, delete and large-tree tests repeated. New: temporary triggers and a validation rule (field changes, extra records, four queries and an update per object with 20 copies, blocked saves, a broken query limit), 57 rules at once, a standard user in German, record types, inactive owners, five simultaneous runs, and conversations in English, Spanish and Hinglish, directly and through Coworker.
- **Found and fixed in that round:** "without contact roles" was sent as `AccountContactRoles`, an empty list, so the roles were copied (now matched by the ending of the name, with a warning for lookalikes); after a broken platform limit the agent offered to retry the same plan; a second record in one request replaced the first plan without a word; "cannot exist without its parent" was read as "cannot be left out".
- **Version 10, 2026-12-24:** 56 Apex tests, 90% coverage (Plan 89, Engine 90, Preview 95, Run 95); a check-only deployment with `RunSpecifiedTests` passed. Live: an account and a contact edited after the preview, both refused, and an unedited plan that ran. Ten tricky requests, compared with the saved plans. One complete clone with a stage reset directly, and one of "everything except cases" through Coworker (20 records). Repeated with the same results: the field comparison, 473 field rules, 21 mixed cases, the 492-record tree.
- **Found and fixed in that round:** "everything except cases" copied only the account and its contract; a filter without its list was refused; an edit after the preview was copied without a word; "everything" skipped lists the user has no access to without saying so; a wrong list name in a filter was blamed on `includeChildren`.
- **Version 11, 2026-12-24, background clones:** 74 Apex tests, 92% coverage. Live: 2,501 records in about 100 seconds and 4,402 records as two copies, every record compared; a trigger that broke the query limit (one part failed at 200 records, the next ran with 50); a trigger that blocked a record halfway (all records made were deleted again); a failure while linking, with 200 of 250 cases already linked to contacts (nothing left); a chain aborted at 1,401 of 1,501 records and resumed by asking for the job; a source record edited during a run (copied with the new value, warning given); conversations with the agent and through Coworker. All earlier copy tests repeated on the restructured engine with the same results.
- **Found and fixed in that round:** the first part of a real background run failed because object details were cached per transaction, which Apex tests hid by running in one; the tests now empty that cache before each part. Undoing left contacts behind while cases still pointed at them, so it now tries leftovers again after the rest is deleted. The Apex tests read the job without field permission.
- **Not yet tested:** an org with much real automation, installing into a second org, the Agentforce panel by hand.
