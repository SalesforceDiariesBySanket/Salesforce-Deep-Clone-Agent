# Agent Spec: Deep_Clone_Agent

Status: BUILT and DEPLOYED. Version 16 published and active (2026-12-24). The Coworker skill is deployed and in My Skills of the org user. The Deep Clone button is on the account, opportunity and case pages. Tested end to end, directly, through Coworker and from the button.
Built and tested in one Developer Edition org.

## Purpose & Scope

An employee agent that copies one record together with its child and nested child records, in a controlled way: preview, confirm, run.

- The model decides **what** to copy: which child relationships, which fields to change, which rows to leave out. It never copies data itself, and record values never pass through it.
- Apex decides **how**: read the tree, copy field by field, re-point lookups, save all or nothing. A large plan is saved in parts in the background and undone if it cannot finish.

Out of scope: editing or deleting records, undoing a clone, trees over the record limit, objects not on the allowed list.

Reached three ways, all using the same actions:

1. Directly in the Agentforce panel.
2. From the Coworker agent, through the skill `deep-clone-record` and `delegate_to_agent`.
3. From the **Deep Clone** button on a record page, which opens Coworker with that skill and the record.

## Behavioral Intent

1. **Preview first, always.** A preview copies nothing. It saves the plan as a draft `Clone_Job__c` and returns the engine's own reading of the request, so what the user confirms is what will run.
2. **The run takes only a job number.** The plan cannot change between confirmation and run.
3. **A job runs once.** The job row is locked during the run. A second call for the same job copies nothing and returns the state of the job. A failed job cannot be run again.
4. **All or nothing.** Any save error rolls the whole clone back. A background clone cannot be one transaction: when it cannot finish, it deletes the records it made. When one of them cannot be deleted, the job says so, and nobody is told that nothing was saved. The error names the object, the fields and, for a picklist field, its active values.
5. **The agent repairs, the user decides.** After a failed run the agent proposes one specific plan change and asks. Two failed runs in a row end the attempt; a run that works resets the count.
6. **Nothing silent.** A field change or an extra relationship is applied only when the user asked for it or agreed to it. The agent may suggest up to three changes that fit what the copy is for.
7. **User-mode data access.** A user can only clone what they can read and create.
8. **A question never copies.** Looking at a job is an action of its own that only reads. The run tool is for a confirmation and the continue tool for a request to go on with a job that was started before. Neither is for finding something out.
9. **A template is a selection, not a permission.** It holds lists, field changes and filters. The record, the number of copies, the limits and the admin rules never come from a template.
10. **One answer, one job.** A yes confirms the plan the user was just shown and nothing else. A job that has stopped goes on only when the user asks for that job. Starting and continuing are two tools with a fixed operation, and Apex refuses the wrong one. When a plan waits for its answer and the talk has since turned to another job, a bare yes names neither: the agent asks which one, with both job numbers.
11. **The plan fixes which records are copied and where they hang; their other field values are read when they are copied.** A record that was deleted, moved to another parent or no longer fits its filter stops the clone. A record that was only edited is copied with its newer values, and the result says so.
12. **Done means checked.** Before a job says done, the records it made are counted, and every link it set after a record was saved has been read back. A copy that is gone, or a link that is not what was set, fails the clone, and what is left is taken back.

## Subagent Map

```mermaid
flowchart TD
    A[start_agent agent_router] -->|always, no model call| B[subagent deep_clone]
    B -->|preview_clone, with a template when named| C[DeepClonePreview: draft job + summary]
    C --> D{what does the user say in a later turn?}
    D -->|changes the plan| B
    D -->|asks about a job| S[check_clone: DeepCloneStatus, reads only]
    D -->|yes| E[run_clone: DeepCloneRun]
    E -->|Done| F[report new record Id and counts]
    E -->|Running| I[DeepCloneBackground: parts of up to 200 records]
    I --> F
    I -->|cannot finish| J[Undoing: delete what was made]
    J --> J1[Failed: nothing is left]
    J --> J2[CleanupNeeded: records left, listed on the job]
    I -->|nothing works on it any more| L[Stopped]
    L -->|user asks to continue that job| X[continue_clone: DeepCloneRun, operation continue]
    X --> I
    J2 -->|user asks to try the cleanup again| X
    X -->|cleanup| J
    E -->|TooHeavy or limit error| K[offer the background]
    K -->|user agrees| I
    E -->|Failed| G[explain, propose one change]
    G -->|failed_runs < 2| B
    G -->|failed_runs >= 2| H[stop: no more previews in this conversation]
    B -->|save_template, list_templates| T[DeepCloneTemplate]
```

## Variables

| Variable | Type | Purpose |
|---|---|---|
| `job_number` | string | Job the last preview saved. |
| `preview_ok` | boolean | True when the last preview saved a usable job. |
| `previewed_this_turn` | boolean | The turn gate. Set by a preview, cleared in `after_reasoning`. |
| `run_status` | string | Status of a run made in this turn: Done, Running, Undoing, Stopped, Failed, CleanupNeeded, TooHeavy, TooSoon, Expired, Busy, NotFound. FailedCounted once counted. Emptied in `after_reasoning`, so it cannot colour the next answer. |
| `continue_status` | string | Status the continue tool returned in this turn. Kept apart from `run_status`, so that asking to continue a job never counts as a failed run. Emptied in `after_reasoning`. |
| `failed_runs` | number | Failed runs in a row. Capped at 2, reset by a run that works. |

## Actions & Backing Logic

| Tool in the subagent | Action | Target | Status |
|---|---|---|---|
| `preview_clone` | `preview_deep_clone` | `apex://DeepClonePreview` | EXISTS |
| `run_clone`, `continue_clone` | `run_deep_clone` | `apex://DeepCloneRun` | EXISTS |
| `check_clone` | `check_deep_clone` | `apex://DeepCloneStatus` | EXISTS |
| `save_template`, `list_templates` | `clone_template` | `apex://DeepCloneTemplate` | EXISTS |

The two template tools use one action. Each sets `operation` as a literal (`save` or `list`), so the model picks a tool by what the user asked and never types the operation. The run and continue tools share an action in the same way (`start` or `continue`).

### preview_deep_clone

Inputs the model fills: `sourceRecord` (Id or Lightning link), `includeChildren`, `excludeChildren`, `clearFields`, `setFields`, `childFilters`, `targetParent`, `copies`, `template`.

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

Outputs: `ok`, `jobNumber`, `recordCount`, `summary`. The summary also names the saved templates for the object when the plan used none, and the user's earlier jobs that have stopped.

Input formats:

- Paths are child relationship names joined from the source record down: `Contacts`, `Menus__r.Menu_Items__r`. `Contacts > Events` is accepted too.
- A nested relationship may be named alone (`OpportunityContactRoles`). It then means that relationship at any level, unless the source record itself has one of that name.
- In `excludeChildren` the ending of a name is enough: `ContactRoles` leaves out every default list whose name ends with it, unless the source record itself has a relationship of that exact name. When an excluded list has a lookalike that is still copied (`AccountContactRoles`, `OpportunityContactRoles`), the preview warns.
- `excludeChildren = all` leaves out every default. Leaving out one path also leaves out the same kind of record on other default paths, unless that path was asked for: contact roles hang under the contacts and under the opportunities.
- `setFields` is `name=value` pairs separated by semicolons. A field name alone (`Name=...`) changes only the record itself; `Object.Field=...` changes every copied record of that object. `clearFields` follows the same rule. A value may contain semicolons. `{value}` or `[value]` stands for the source value. `+30d` or `-7d` moves a date. `today` and `null` are allowed.
- `childFilters` is `path=condition` pairs separated by semicolons. The condition is a SOQL WHERE condition on the child object.
- `targetParent` copies the children into an existing record of the same object. The source record itself is then not copied.
- `template` is the name of a saved template for the object of the source record. See Templates below.

### run_deep_clone

Inputs: `jobNumber` and `inBackground` (model), `operation` (literal: `start` in `run_clone`, `continue` in `continue_clone`), `draftValidMinutes` = 60 and `minReadSeconds` = 15 (literals). Outputs: `ok`, `status`, `newRecordId`, `resultMessage`.

Status: Done, Running, Undoing, Stopped, Failed, CleanupNeeded, Draft, TooHeavy, TooSoon, Expired, Busy, NotFound or Refused.

- **start** runs a draft. A job that is no longer a draft is never copied again and never continued: the action returns its state, in the same words as the check action, and for a stopped job says that it changed nothing. No operation means start.
- **continue** goes on with a job that has stopped (`Stopped__c`), where it left off, and starts the undo of a `CleanupNeeded` job again. It never starts a draft. On any other job nothing happens and the state is returned.
- **An operation that is neither** returns `Refused` before any job is read or written. The agent's two tools send a fixed operation, so this is for a flow or another agent that calls the action itself.
- The job number is read from the usual ways to write it: "CLONE-0012", "clone job 12", "Job No. 12", "#12", with punctuation around it. Any other text names no job: a count ("3 copies"), two numbers, or a number inside a sentence. The check, run and template actions read it with the same code.

`newRecordId` is empty when children were copied into an existing record: that record is not new.

### check_deep_clone

Input: `jobNumber`, optional. Outputs: `status`, `newRecordId`, `resultMessage`.

Reads one job of the running user, or without a number their ten latest jobs. It has no insert, update or enqueue, so no wording of a question can make it copy. Status: Draft, Running, Undoing, Stopped, Done, Failed, CleanupNeeded, NotFound or List. For a draft it returns the saved plan and says that nothing was copied.

### clone_template

Inputs: `operation` (literal), and for `save`: `jobNumber`, `templateName`, `note`, `replaceExisting`; for `list`: `forObject`. Outputs: `ok`, `message`.

- **save** stores the selections of a job the user previewed: `includeChildren` (as asked, so "all" stays "all"), `excludeChildren`, `clearFields`, `setFields`, `childFilters`. A plan with none of these is refused. A name another user has for the same object is refused. The user's own template of that name is replaced only with `replaceExisting`, which the agent sets after the user agreed. When the user has more than one template of that name, which a rename on the tab makes possible, nothing is replaced and the answer says why. The answer says that everyone who can use the agent sees the template with its values. Before saving, the agent looks at the values of the plan and asks first when one looks as if it belongs to one person or one record. That is the model's judgement, not a filter.
- **list** returns up to 50 templates with what each one holds, for all objects or one.

## Gating Logic

| Gate | Where | Rule |
|---|---|---|
| Turn gate | Agent Script | `run_clone` is `available when previewed_this_turn == False`. A preview and its run never share a turn. |
| Read time | Apex, value from Agent Script | A job previewed less than `minReadSeconds` ago returns TooSoon and copies nothing. Coworker can fit two agent turns into one of its own, which the turn gate cannot see; measured, it did so in 8 seconds. |
| Questions | Agent Script and Apex | Every question about a job goes to `check_clone`, whose Apex only reads. The instructions and the description of `run_clone` both say that it is never for a question, because on a draft it copies. |
| Start or continue | Agent Script and Apex | Two tools on one action, each with a literal `operation`. `start` runs a draft and changes nothing on any other job. `continue` gives a stopped job a new chain, so the old one can do nothing more, or starts the undo of a `CleanupNeeded` job again. It never starts a draft. |
| Retry cap | Agent Script | `preview_clone` is `available when failed_runs < 2`. |
| Job checks | Apex | The job must be Draft, created by the running user, not older than `draftValidMinutes`, and cover exactly the records the preview found, unedited since (Id and last modified date). Two runs at once: the second gets status Busy or the state of the job. |
| Allowed objects, depth, record cap | Apex, values from Agent Script | Checked at preview and again at run. |
| Clone rules | Apex, values from custom metadata | Read at preview, at run, and in every part of a background clone. When they differ, a draft returns Expired and a running clone is undone. |
| Templates | Apex | Only selections are stored. They are merged into the request before the plan is worked out, so every check above applies to the merged plan. |

The confirmation itself is the model's reading of the user's message, and so is the job a yes belongs to. The instructions say that a bare yes confirms only the plan shown in the last message, and only when that message asked nothing else. A preview therefore names a stopped job as a note, never as a question, and when it is not clear which job is meant the agent asks. One case is spelled out: a plan waits, the user asks about another job, and then says only yes. The agent then calls no action and asks which of the two is meant. The Coworker skill has the same sentence. When the request comes through Coworker, the "wait for yes" step is in the skill text. The hard controls are the turn gate, the read time, the job checks, the limits and the clone rules. The read time is a time check, not proof that a person confirmed: a calling agent that waits longer than 15 seconds and then claims a yes is stopped only by its own instructions.

## Engine rules (as built)

- **Default children:** a child relationship is copied by default only when its parent field is required, deleted with the parent, and points at one object. Everything else is opt-in through `includeChildren`. Files, notes, activities, emails and team members are always opt-in. Feeds, history, shares and similar bookkeeping are never copied.
- **Everything:** `all` in `includeChildren` stands for the record's own related lists that hold records, minus the excluded ones. The saved plan names them, so the run copies what the user saw. Lists that could not be checked for records are named in a warning and are not included.
- **A filter includes its list:** a path in `childFilters` is copied without being named in `includeChildren`.
- **Business warnings, preview only:** won opportunities (unless the plan sets a stage), active duplicate rules for the objects in the plan, files that are shared rather than copied, and records the user cannot see. The last check runs in system mode and says only which related list is affected, never which records or how many. It does not use the user's filters, because a filter could be used to guess hidden values. It counts instead of reading rows, and when the plan is too wide to check a list, the preview names that list.
- **Fields:** every field the user can set on create is copied. Formula, auto-number, roll-up and system fields are skipped. Unique and external ID fields are left empty and listed in the preview. Custom fields the user cannot read or set are listed as not copied.
- **Lookups:** to the parent in the tree, the new parent. To another record in the tree, its copy (patched in a second pass when that copy does not exist yet, for example a parent case). To a record outside the tree, the same record as the source. After every such second pass the fields are read back (`requireLinks`): a link that is not what was just set means that automation changed it on save, and the clone fails with the object, the field and the record. A copy that cannot be read at all at that point fails the clone too, with a message of its own.
- **Copies are counted before done** (`requireAll`): one count per object over the Ids the job made, in system mode and without sharing, so that a copy the user can no longer see is not taken for a deleted one. A missing record fails the clone. A normal run rolls back; a background clone is undone, and a record the children were copied into is never part of that.
- **Parent as planned:** a child is saved only under the copy of the parent it had in the plan. The plan keeps one short hash for every 200 source records of a list: each record with the record it hangs under (`Node.links`). The hashes are part of the plan's fingerprint. A normal run holds each record against what its own walk found. A background part first reads the groups it takes from again and compares the hashes, then holds each record against what it has just read. A source record that was moved, also to another parent of the same plan, or lost its parent stops the clone: a normal run rolls back, a background clone is undone.
- **Filters hold when a record is copied:** the rows of a part are read with the filter of their list. A record that no longer fits is treated like a deleted one, and the error names the filter.
- **Order of levels:** a lookup that must be filled on create, or cannot be changed afterwards, can only point at a copy that already exists. A level with such a lookup to another level is copied after it, where the tree allows it. Where it does not, the preview warns how many copies will keep pointing at the original.
- **Each source record is copied once,** on the first path that reaches it. A list asked for only below the second path is refused with the path to use when all its parents came through the first path, and gets a warning with the number when only some did.
- **Blank stays blank:** an empty source field is written as empty, so Salesforce does not fill in the field's default value. A field in `clearFields` is not sent, so its default applies; the preview says which.
- **Contracts and orders start as Draft** when the source is activated, because Salesforce does not allow creating an activated one. The preview says so.
- **An order whose contract is not copied** loses its contract link when the account is copied, because a contract of another account cannot be used. The preview says so.
- **Emails** get their own new task. The link to the original email's task is never copied: deleting the copy would delete that task. Tasks that belong to copied emails are therefore not copied a second time.
- **Junction copies that touch existing records** (contact roles on opportunities outside the clone, storefronts on existing marketing events) are listed in the preview under "Also linked to existing records".
- **Copies are saved together:** rows are read once per level and all copies of a level are inserted in one call, so 20 copies cost the same queries as one.
- **Copied into an existing record:** the job has no new top record. `New_Root_Id__c` and `newRecordId` stay empty, and the result says that the existing record must not be deleted to undo the clone.
- **Result text:** names up to 20 new top records and counts the rest, so a job with many copies does not push its warnings out of the text. Warnings are added while they fit in 30,000 characters. When some do not fit, the text says how many, and its closing lines are never cut off.
- **Refused at preview:** a placeholder for another field (`{Email}`) in a new value, a required field cleared, a value too long or of the wrong type, an Id of another object, a change to the parent link, a path both included and excluded, a path deeper than the limit, too many different related lists or rows for one transaction, a background plan whose list of records does not fit on the job.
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
- **State on the job:** `Work__c` lists the source records, `Created_Ids__c` the new ones in the same order. Both are saved in the transaction that saves the records, so the job always knows what exists.
- **Chain:** one queueable per part. Its finalizer starts the next one, so the queueable a part may start stays free for the org's own automation, `@future` calls keep working, and the chain length limit of Developer Edition orgs does not apply.
- **One chain per job:** `Chain__c` names the chain that works on the job. A part locks the job row and does nothing when the job names another chain or is finished. A job that is continued gets a new name, so a part of the old chain that turns up late cannot copy anything twice.
- **Part size:** a part takes up to 200 records of one level. After a broken limit the next part takes a quarter, down to 1. The size belongs to the level and the phase (copy, link, undo): the next level starts with 200 again. The finalizer keeps what the part learned before it broke the limit, which is how it knows the level.
- **Locks:** a part that cannot get its rows saves nothing, waits a minute and runs again.
- **Giving up:** one counter. Five parts in a row that save nothing, or a limit broken by a single record, and the job is undone. Five is the number of times Salesforce lets a finalizer start a failed job again. The decision stands until it is on the job: when the job row cannot be locked at that moment, the counter is not reset, so the next part that saves nothing gives up at once. A part that does save its records shows that the job is no longer stuck, and the count starts again.
- **Every part reads the admin rules again.** When they differ from the plan, the clone is undone: the records made before cannot be made to fit the new rule.
- **Every part checks its records first:** still there, still under the same parent (see Parent as planned), still inside the filter.
- **Links:** right after a part has saved its records, every waiting lookup whose target has a copy by now is set, in the same transaction and from the same read as the other fields. Only a lookup to a record of a later part waits. The job keeps which copies wait for which field (`Work.waits`): one bit per record of a level and field, so 5,000 records take 1,250 characters.
- **Last pass:** once all records exist, the copies that wait are handled, and no others. The link of a waiting copy is set from the source as it is then: a record of the clone gives its copy, a record outside gives itself, and a source that has lost the link empties the field of the copy. Whatever was put into that field of the copy in the meantime is replaced. A copy that never waited is not read again, so a later edit of its source does not reach it. When the source of a waiting copy is gone, or a link cannot be worked out, the clone is undone. The links are read back like any others, so a job never ends as done with a waiting link missing or changed. Blocked fields are checked for values that came back; for that, every copy of a level with field rules is read.
- **Before done:** the copies are counted (see Engine rules). Then the job says done.
- **One version per job:** the notes on the job carry a format number. A part that finds notes of another format, from a job started before an update, does not guess what they mean: the clone is undone and the error says so. An undo or a cleanup needs no notes and works across versions.
- **Room for the notes:** after every part the notes are held against the size of their field. Notes that would not fit fail the part, and the clone is undone, instead of being saved cut off.
- **Warnings on the job:** at most 20, each up to 300 characters, then one line saying that there were more.
- **A failed link update names its kind of error.** A locked row is therefore recognised as a lock: the part waits and runs again, it is not undone.
- **Undo:** status `Undoing`. `Work__c` is emptied first: the list of source records is of no use to an undo, and the room is needed for its notes. Newest records first, one object at a time, in system mode, only Ids the job itself created. Records that cannot be deleted yet (a contact while a case points at it) are tried again after the rest, as long as that helps.
- **End of an undo:** `Failed` when nothing is left. `CleanupNeeded` when records remain: their Ids stay in `Created_Ids__c`, the reason is in `Error__c`, and the agent never offers to run or preview that clone again as if nothing had happened. Continuing such a job starts the undo again with the records that are left. A record that is already gone counts as deleted, so after a clean-up by hand, or once the cause is gone, the job ends as `Failed`.
- **Stopped:** the formula field `Stopped__c` is true for a Running or Undoing job without a chain, or without a change for 10 minutes. A chain that cannot start its next part clears `Chain__c` and notifies the user. A job that has only been quiet for 10 minutes is reported as most likely stopped, because a slow queue looks the same. Continuing is safe in both cases: the chain token keeps a late part from copying anything twice. Nothing restarts a stopped job by itself: its user asks to continue it, through the agent or through Coworker. The list view **Needs attention** on the Clone Jobs tab shows stopped jobs and jobs that need cleanup.
- **End:** a custom notification (`Deep_Clone`) to the user: done, failed, cleanup needed, or stopped.

## Templates (`DeepCloneTemplate`, `Clone_Template__c`)

- **What is stored:** `Object__c`, a note, and `Plan__c`: the five selection inputs as JSON. Nothing else of a plan.
- **Merge:** the template's selections go under the request. A list the request leaves out is not brought back by the template, with everything below it. A list the request copies or filters is not left out by the template. A field the request sets is not emptied by the template, and the other way round. For the same field or path the request's value wins. The two are compared after every name has been worked out, so `Name`, `Account.Name` and `Contacts.Description` are recognised as the same field of the same records, however each side wrote them. A rule of the request for the record itself leaves the template's rule for the other records of that object in place, and the summary then says "other than the record itself".
- **Which one:** by name and object. The user's own template when they have exactly one of that name, otherwise the only one of that name. Templates that cannot be told apart are refused, with their owners' names. Saving follows the same rule: with two own templates of one name, neither is replaced. The agent keeps names apart when it saves; the database has no unique key for them.
- **What the plan keeps:** the rules that take effect. A template rule that the request replaced altogether is taken out of the stored request and out of the list of template rules. A template saved from that plan therefore gives what the plan showed, not the value the plan had replaced. One more case needs a rule of its own. A template can leave several fields of the top record empty with one rule (a whole address), and the request can set one of them for every record of that object (`Account.BillingCity`). In the plan the request wins. In a template saved from it both would be template rules, and there a rule about the record itself wins over a rule about its object. So the stored request also says the request's value about the top record itself: that changes nothing in the plan, and the saved template keeps the value.
- **Then a normal preview:** limits, allowed objects, admin rules, access and warnings apply to the merged plan. The summary names the template. The job keeps the merged plan, so a template that changes later does not change a plan the user has seen.
- **Access:** read and written by Apex in system mode; access to the class comes with the permission set. The object is public read-only, so the owner or an admin renames or deletes a template on the Clone Templates tab. The permission set gives no right to create a template by hand: its content only ever comes from a plan the engine has checked.

## The button (`deepCloneButton`, quick action `Deep_Clone`)

- A Lightning web component without a screen, used as a record action. It navigates to `/lightning/coworker?c__term=<skill>deep_clone_record</skill> <record Id>&c__ts=<time>`, in the same tab.
- Coworker opens a new conversation with the skill chip and the record, and the skill runs as if the user had typed the request. The button copies nothing and calls no Apex.
- Quick actions exist for Account, Opportunity and Case. Another object needs a copy of the quick action file under its own name, and has to be on `allowedObjects`.
- These URL parameters were read from Coworker's own page scripts. Salesforce does not document them.

## Limits and known gaps

- A plan over `maxRecords` is refused at preview. Automation that breaks a limit for one record alone cannot be helped by the background either.
- A background clone can be seen while it is unfinished, and messages sent by automation cannot be taken back. Records that automation made elsewhere are not deleted by the undo, and something a person added below an unfinished copy is deleted with it.
- No undo action. `Clone_Job__c.Created_Ids__c` holds every created Id, newest level last, so a clone can be removed by deleting those Ids in reverse.
- Custom fields and links the user cannot set are listed as not copied. Other standard fields the user cannot set are not listed.
- An admin field rule stops the copy of a value, not every way to work it out. To hide an amount, block the line item prices as well.
- A field rule covers fields, not text that repeats the value elsewhere. A blocked contact email still shows in copied case emails (`EmailMessage`); add a clone rule for that object to keep it out.
- Case emails can be reached by two paths (`Emails`, `EmailMessages`). They are copied once, but the preview still lists the other path as not included.
- If automation in the org breaks a platform limit during a normal run, nothing is saved and the job stays Draft. The agent then offers to run the same job in the background.
- The plan is worked out in one transaction, at preview and again at run. A tree that is too wide for that is refused with a message, not planned in the background.
- A draft keeps the limits and allowed objects it was previewed with for up to `draftValidMinutes`.
- A stopped job waits for its user. There is no scheduled job that restarts it.
- A lookup that waits for a later part is read again at the end. If someone changed it on the source in between, the copy gets the newer value. What was put into that field of the copy in between is replaced.
- Only links that are set after a record was saved are read back. A field that automation changes while a copy is created is not compared with the source: copies are saved as normal records, and the result says that automation ran.
- The count of the copies and the read-back happen in the last part and lock nothing. A record deleted in that same moment, or after the job said done, is not noticed.
- A job is finished by the version that started it. A job that is running or stopped at an update is undone when it goes on.
- Every background part walks the job's whole list of records to find its place. Measured at 5,000 records: about 150 ms of the 60 seconds of CPU a part may use.
- An Id that was read back from the saved work of a job is written with 15 characters where one from a query has 18. Ids are therefore compared as Ids, or by their first 15 characters, never as text.
- The agent platform masks anything shaped like a web address in replies, including `Account.Name` and `Contacts.Events`. Summaries and results therefore use ` > ` between names and give a record Id and a `/lightning/r/...` path, never a full URL.
- In the chat, a record page does not pass its record to the agent or the skill. The user gives the Id, the link or a name, or uses the button.
- The button depends on undocumented URL parameters of Coworker.

## Metadata

| Type | Name |
|---|---|
| AiAuthoringBundle | `Deep_Clone_Agent` |
| ApexClass | `DeepClonePlan`, `DeepCloneEngine`, `DeepCloneBackground`, `DeepClonePreview`, `DeepCloneRun`, `DeepCloneStatus`, `DeepCloneTemplate` |
| Apex tests | `DeepClonePlanTest`, `DeepClonePlanRefusalTest`, `DeepCloneRunTest`, `DeepCloneBackgroundTest`, `DeepCloneStatusTest`, `DeepCloneTemplateTest`, with `DeepCloneTestData` |
| CustomObject | `Clone_Job__c` (14 fields, list views All and Needs attention), `Clone_Template__c` (3 fields, list view All) |
| CustomTab | `Clone_Job__c`, `Clone_Template__c` |
| Custom metadata type | `Clone_Rule__mdt` (4 fields, a validation rule, a list view) |
| Custom metadata records | `Example_Asset`, `Example_Account_Revenue`, `Example_Email`, all inactive. In the repository they are in the `examples` folder, outside the setup, so installing a newer version never switches a rule off |
| Layout | `Clone_Job__c-Clone Job Layout`, `Clone_Template__c-Clone Template Layout`, `Clone_Rule__mdt-Clone Rule Layout` |
| LightningComponentBundle | `deepCloneButton` |
| QuickAction | `Account.Deep_Clone`, `Opportunity.Deep_Clone`, `Case.Deep_Clone` |
| Notification type | `Deep_Clone` |
| PermissionSet | `Deep_Clone_User` (agent access, Apex classes, read on `Clone_Job__c`, read, edit and delete on `Clone_Template__c`, both tabs) |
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
- **Version 12, 2026-12-24, after a production-readiness review of version 11:** 101 Apex tests, 93% coverage (Plan 91, Engine 93, Background 95, Run 93, Preview 96, Status 100, Template 100). Live, with the agent: jobs listed; "How far is CLONE-…? Is it done?" about a draft (answered as a draft, job still Draft); a template saved, listed and used with a different name on top (the request won); a run from a template; contacts copied into an existing account (no new record on the job, and asked how to undo it, the agent named only the copied contact). Live, through Coworker: a plan from a template, a status question on a draft, a run, a template saved, and a stopped job continued. Live, the button: shown on the account, opportunity and case pages; clicked on the account, it opened Coworker in the same tab with the skill, the record and the plan. Live, background: 451 records (300 contacts that report to each other, 150 cases) in 13 seconds and 8 parts, every link inside the copy; three copies with 1,353 records, aborted after all records existed and before their links were set, shown as stopped after 10 minutes, continued through Coworker, every link inside its own copy; a trigger with one query per contact (the part of 200 failed, the contacts went on in six parts of 50, the cases and links after them in full parts, 13 parts in all); a trigger that blocked one contact together with one that stopped the copied account from being deleted (351 records made, 350 deleted again, the job CleanupNeeded with the one account listed, the agent said so and refused to run the job again). A finalizer was also checked on its own: what it is told after it was attached is still there when the job dies of a limit.
- **The twelve findings of the review, and what answers them:**
  1. A question about progress could start a copy: `check_clone`, read-only, and the wording of `run_clone`.
  2. A copied child could land on an unrelated parent: the engine saves a child only under the copy of its planned parent.
  3. "Nothing was saved" while records remained: statuses `Undoing` and `CleanupNeeded`, in Apex, the agent and the skill.
  4. Undo advice could point at an existing record: no new top record for a copy into an existing record, and the advice names only the copies.
  5. The notes of an undo could outgrow their field: `Work__c` is emptied when the undo starts, and a plan that would not fit is refused at preview.
  6. A part that had shrunk never grew again: the size belongs to one level and phase, one counter decides when to give up, a lock no longer counts as a failure of the job.
  7. A small copy could break limits before it started: counting instead of reading rows, a budget of queries and rows for the walk, warnings for what could not be checked.
  8. "Everything" could become a partial plan without a word: unchecked lists are named, a default list that cannot be read is named, and a list below a second path is refused or warned about.
  9. Recovery depended on the channel and a clock: the chain token, `Stopped__c`, and "continue" through the agent and through Coworker.
  10. Links could point back at originals: levels are ordered by the lookups that cannot be set later, and the preview warns where that is not possible.
  11. Admin rules had different lifetimes: every background part reads them again.
  12. Long results could lose their warnings: up to 20 top records are named, and the skill is told to drop no warning.
- **Suggestions of the review that were not taken, and why:** separate work-item and Id-mapping objects (the state fits on the job up to the 5,000-record cap, and a plan that does not fit is refused); a scheduled watchdog (a stopped job is visible, its user is told, and one sentence continues it; a scheduler can be added later without changing anything else); a stored approval record (the yes stays the model's reading, backed by the turn gate, the read time and the read-only check action); planning in the background (a tree too wide to plan in one go is refused with a message); a new policy version for drafts when limits change (a draft is valid for at most 60 minutes).
- **Version 13, 2026-12-24, after a second review, of version 12:** 117 Apex tests, 93% coverage (Plan 91, Engine 93, Background 95, Run 94, Preview 96, Status 98, Template 100). The setup's deploy command was run for real from the repository copy with all six test classes: 53 components, 117 tests passed. Live, background: three jobs whose first part was aborted showed as stopped after 10 minutes; `start` on a stopped job changed nothing and `continue` started it again; a contact moved between two child accounts of the plan while its job was stopped (the clone went on, stopped with the reason and left nothing); an open deal of a filtered plan won while its job was stopped (stopped, named the filter, left nothing); a stopped job continued to the end with every link inside its copy; 1,501 records (1,200 contacts that each report to the next one, 300 cases that point at contacts) in 75 seconds and 18 parts, every manager and every contact inside the copy. Live, with the agent, traces read: a new plan while an older job was stopped (the plan named it as a note, "yes" called the run with `start` for the new job only, the old job went on when asked for by its number); a template with an email address in it (the agent named the address, said that others will see it, and saved only after a yes); a preview, a run and "run that same job again". Live, through Coworker with the new skill text: the same two-job conversation, with a bare "Yes" that ran only the new plan, and the old job continued after its own question. All 30 records of the six small jobs were checked, no link pointed outside its copy, and every test record was deleted. Live, cleanup: three small background clones that a test trigger made fail, with a second trigger that kept the copied account from being deleted, all ended as `CleanupNeeded` with one record listed. `start` on such a job changed nothing. `continue` while the block was still there ran the undo and came back to `CleanupNeeded` with the same reason. With the block gone, the published agent continued the first job (trace: `run_deep_clone` with `operation = continue`) and it ended as `Failed` with nothing left; the second ended the same way after its record had been deleted by hand; the clean-up script deleted the record of the third and closed it. Both triggers were removed again. Live, templates: a template that sets `Name` and `Contact.Description`, used with a request that sets `Account.Name` and clears `Contacts.Description`: the copy had the name and the empty descriptions of the request, and the template alone gave its own values (run in the org and rolled back). Also checked: an example rule switched on in the org stayed on through the setup's deploy command; the skill installer against ten scripted answers; the time one part spends finding its place in a job of 5,000 records (about 150 ms).
- **Found and fixed in that round:** an Id read back from the saved work of a job is written with 15 characters where one from a query has 18. The first draft of the new parent check compared them as text, so every background part that copies child records would have stopped the clone with a false "moved to another parent". The Apex tests caught it (16 of them failed) before any live run. The agent version published first (13) answered "run that same job again" with a new plan instead of saying that the job had already run; one sentence in the instructions fixed that, and version 14 is the active one.
- **The seven findings of the second review, and what answers them:**
  1. A child moved between two parents of the plan landed under the wrong copy: the plan keeps where every record hangs (`Node.links`), each background part reads its groups again and compares, and a record is saved only under the copy of that parent.
  2. A deal that was won during a background clone was still copied: the rows of a part are read with the filter of their list.
  3. A link could vanish while the job said done: links are set with the record where the target exists, the rest are filled at the end from the source, and a link that cannot be set undoes the clone.
  4. One "yes" could confirm a plan and continue an old job: two tools with a fixed operation, Apex that refuses the wrong one, a stopped job named as a note only, and one question per reply.
  5. Repeating the setup's deploy command switched example rules off: the examples are outside the setup, in their own folder, deployed once on request.
  6. A template's value could beat the user's when the field was written differently: request and template are compared after every name has been worked out, and the request wins.
  7. A job stayed in Needs attention after a clean-up by hand: continuing it runs the undo again, records that are gone count as deleted, and the job closes as Failed. The clean-up script does that itself when the job's own user runs it.
- **Smaller points of the same review:** a job number written with other text is read when it holds exactly one number; a job keeps at most 20 short warnings and says when there were more; a result never drops a warning without saying so; a quiet job is called "most likely stopped"; saving a template says who will see it, and the agent asks before it saves a value that looks personal; two templates of one name are refused, not guessed; the skill passes `target_parent` and finds a case by its number; the skill installer stops on an unexpected answer.
- **Suggestions of the second review that were not taken, and why:** a stored state for every waiting link, or undoing the clone when a waiting link's source changed (links are set in the same part where possible; the few that wait take the source's value at the end, which is the same rule as for every other field of a record copied late); a stored approval record (the yes stays the model's reading; what code can decide, start or continue, it now decides); a unique key for template names (names are kept apart when saving, and a clash is refused when used); refusing a job number that comes with other text (people and Coworker write "clone job 12"; two numbers are refused).
- **Version 15, 2026-12-24, after a third review, of version 14:** 135 Apex tests, 93.6% coverage (Plan 92, Engine 93, Background 98, Run 94, Preview 96, Status 98, Template 100). The classes were deployed three times from the repository copy with all six test classes, the last time 14 classes with 135 tests, all passed. Live, links: an account with 210 contacts, 108 of them with a manager (107 report to one contact that is copied in the last part), cloned five times in the background at once. A test trigger held four of the clones at one part by refusing it with the text Salesforce uses for a locked row; the part waited a minute and ran again. While they waited: (a) a copy that was waiting for its manager was given a manager outside the clone, and the source of a copy without a manager was given one: the job ended as done, the first copy reported to the copy of its planned manager, the second was left as it was copied, and all 108 managers were inside the copy; (b) a copy was deleted: the job failed with "1 of the 210 Contact records this clone had made no longer exist" and deleted the rest; (c) a second test trigger emptied the manager of marked copies on every update: the job failed with the read-back error, once for a link set in the same part and once for a link set in the last pass, and nothing was left; (d) contacts copied into an existing account, with one copy deleted meanwhile: the job failed in the same way, and the existing account kept exactly the contact it had. Live, size: an account with 4,999 contacts, 4,998 of which report to one manager who is copied last, so nearly every link waits. With one contact more (5,001 records) the preview refused. 5,000 and 4,999 records (the second through a filter), started together, ended as done after 4 minutes 25 and 4 minutes 29 seconds, in 102 parts; in each copy every one of the 4,998 and 4,997 managers was the manager inside that copy. Live, templates, run in the org and rolled back: a template that names the copy, used with another name on top and saved as a second template, which then gave the new name; the same with a field the plan left empty; a template that empties the billing address of the record, used with a city for every account on top and saved as a second template, where the plan and the second template each gave a copy with the city and without the street; two templates of one name with one owner, where saving a third plan under that name was refused with and without replace, and both stayed as they were. Live, job numbers: "3 copies", "copy 3 of them", "12 records, please" and "CLONE-0128 (3 copies)" named no job, "clone job #128" and "Job No. 0128" did; an unknown operation returned Refused on a draft and on a stopped job, and both were unchanged. Live, with the agent, traces read: a stopped job, a new plan, a question about the stopped job, then "yes" or "go ahead", twice with the local copy and twice with the published agent (versions 15 and 16). Each time no action was called, and the agent named both jobs and asked which one; "Continue CLONE-…" then continued only the old job and "Run CLONE-…" ran only the new plan. With nothing else open, "yes" after the question about a stopped job continued it, and "yes" to a plan ran it. Live, through Coworker with the new sentence in the skill: the same conversation, where "Yes" started nothing (no background part was queued until "Continue CLONE-…" was said, and the plan stayed a draft) and Coworker asked which of the two; and a stopped job alone, where "Yes" continued it. All test records, jobs and both test triggers were removed again.
- **Found and fixed in that round:** the agent version published first (15) once showed "every other field is copied as it is" under an "Admin rules" heading that the preview does not have. One sentence in the instructions answers that (keep every line under the heading the preview gave it), and version 16 is the active one. The first wording of the read-back error named the field with a dot, which the agent platform masks in a reply; it now uses ` > `. A last read of the changed code before it was pushed found three more gaps of the kind the review had named, each closed with a few lines and its own Apex tests: a waiting link whose source had lost it in the meantime kept whatever had been put on the copy (the last pass now empties it); a copy that could not be read back after its links were set was reported as a changed Id (it now says that the copy was deleted or is out of reach); and a template saved from a plan could lose a value inside an address that the plan's own template empties (see "What the plan keeps" above).
- **The five findings of the third review, and what answers them:**
  1. A background job could say done with a link to the wrong record: the job keeps which copies wait for which link, the last pass sets exactly those and replaces what was put there, a copy that never waited is not read again, and every link set after a save is read back.
  2. A job could say done although a record it had made was deleted: the copies are counted before done, in a normal run and in the background, and a missing one fails the clone. A record the children were copied into is never taken back.
  3. A template saved from a plan could bring back a value the plan had replaced: the plan keeps only the rules that take effect, so a template saved from it does what the plan showed.
  4. Replacing could overwrite the wrong one of two templates with one name: with more than one own template of that name, nothing is replaced.
  5. A count was read as a job number, and an unknown operation started a draft: only the usual ways to write a job number are read, and an operation that is neither start nor continue is refused before anything is read.
- **The review's other points:** the conversation it asked to replay is above; one sentence was added to the agent and one to the skill. A job row that cannot be locked when the job gives up: the count is no longer reset, so the next part that saves nothing gives up at once; covered by an Apex test with a simulated lock. A job started by an earlier version: the notes carry a format number, such a job is undone with a message, and the README says to let jobs finish before an update; covered by an Apex test. Clones of 4,999, 5,000 and 5,001 records: run live, see above.
- **Suggestions of the third review that were not taken, and why:** making the optional examples command safe to repeat (it is a plain deployment of three example records, the README says to run it once, and the setup itself never touches a rule); repairing a link that automation changes on save (the clone sets its link once and reads it back; when automation changes it, people have to decide, so the clone fails and names the field); ending as done with fewer records when a copy was deleted (a clone is all or nothing, so it fails and takes the rest back). The eight tests the review proposed were not applied as they were; each of their cases is covered by one of the 18 new tests.
- **Not yet tested:** an org with much real automation, installing into a second org, the Agentforce panel by hand. A real row lock held by another user: the wait was run live in version 15, but with a lock simulated by a test trigger. Covered by Apex tests only: giving up while the job row is locked, a job started by an earlier version, a copy that automation deletes during a normal run of up to 500 records (the count itself is tested directly), a waiting link whose source lost it while the clone ran, and a copy that cannot be read back after its links were set. The 5,000-record clones ran in an org with duplicate rules and two idle test triggers, but without other automation on contacts.
