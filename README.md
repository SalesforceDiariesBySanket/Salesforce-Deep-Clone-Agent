# Salesforce Deep Clone Agent

Salesforce's Clone button copies one record. This agent copies a record **together with its related records**: an account with its contacts, opportunities and products, for example. You ask in plain language.

> "Deep clone the Harborview account with its contacts and open opportunities. Call the copy Harborview FY27."

It always works in three steps:

1. **You ask.** The agent shows you a plan. Nothing is copied yet.
2. **You check the plan** and change it if you want to.
3. **You say yes.** Everything is copied. If anything fails, nothing is left behind.

![The plan: what will be created, what is left out, which fields change](docs/images/1-preview.png)

**Go to:** [How to use it](#how-to-use-it) · [Setup](#setup) · [How to test it](#how-to-test-it) · [Choose what is never copied](#choose-what-is-never-copied) · [If something goes wrong](#if-something-goes-wrong)

## How to use it

Open Coworker and type your request.

You can also open the Deep Clone Agent in the Agentforce panel. There, give it the record's Id or link instead of its name.

### 1. Ask for the copy

Say which record, which related records, and what to call the copy. You get a plan like the one above, with a job number such as `CLONE-0128`.

### 2. Change the plan if you want to

Just say what to change. You get a new plan with a new job number.

![A changed plan with a new job number](docs/images/2-changed-plan.png)

### 3. Say yes

![The result, with the number of records created](docs/images/3-done.png)

### 4. Open the copy

The new account has both contacts and both open opportunities.

![The new account with its contacts and opportunities](docs/images/4-new-account.png)

The close dates moved by a year, as asked: 31 Dec 2026 became 31 Dec 2027, and 29 Nov 2026 became 29 Nov 2027.

![Both close dates moved by a year](docs/images/5-date-shift.png)

### Things you can say

| You want | Say, for example |
|---|---|
| More related records | "with its contacts and cases" |
| Records below those | "with its menus and their menu items" |
| Only some of them | "only the open opportunities" |
| Something left out | "without the contracts and contact roles" |
| Everything, or nearly | "with everything except the cases" |
| A new name | "call the copy Harborview FY27" |
| Dates moved | "move the close dates by a year" |
| A field changed or emptied | "set the stage to Prospecting", "leave the billing address empty" |
| Several copies | "make 3 copies" |
| Related records copied into an existing record | "copy the menus of this storefront into that one" |

"Everything" means the related lists of the record itself. Records further down are listed in the plan, and you can add them.

The plan also warns you about things that are easy to miss: won deals that would count as revenue twice, possible duplicates, files that are shared rather than copied, and records you don't have access to.

Some records come along without asking, because they can't exist without their parent, such as contracts and opportunity products. The plan lists them, and you can leave them out.

### Large records

Up to 500 records are copied at once, while you wait. A larger copy, up to 5,000 records, runs in the background. The plan says so before you say yes.

- Ask "how far is CLONE-0128?" at any time. You also get a Salesforce notification when it's done or has failed.
- About 2,500 records took under 2 minutes in the test org. Automation in your org makes it slower.
- Until it's done, the copy can be seen but isn't complete.
- If it can't finish, the records it made are deleted again. Emails that your automation has already sent can't be taken back.

If your org's automation is too heavy for a normal copy, nothing is saved and the agent offers to run the same plan in the background.

### See what was copied before

Every plan and every copy is saved as a **Clone Job** record: what was planned, what happened, and the new record's Id.

![A clone job record](docs/images/6-clone-job.png)

## Setup

**You need**

- An org with Agentforce turned on, and permission to deploy and manage agents. Use a sandbox or a Developer Edition org first.
- [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) with the `sf agent` commands (built with 2.162.7).
- For Coworker only: the Agentforce Coworker in your org, and Python 3.9 or later.

Download this repository and run the commands from its main folder. Replace `myorg` with a short name for your org.

**1. Log in**

```bash
sf org login web --alias myorg
```

**2. Choose which objects can be copied**

Open [Deep_Clone_Agent.agent](force-app/main/default/aiAuthoringBundles/Deep_Clone_Agent/Deep_Clone_Agent.agent) and find this line:

```
with allowedObjects = "Account,Opportunity,Case,Storefront__c,Menu__c,Marketing_Event__c"
```

The last three come from the demo org. Replace them with your own objects, or remove them. Only the record you start from has to be on this list, not its related records.

**3. Deploy the code**

```bash
sf project deploy start -o myorg --source-dir force-app/main/default/objects --source-dir force-app/main/default/classes --source-dir force-app/main/default/layouts --source-dir force-app/main/default/customMetadata --source-dir force-app/main/default/notificationtypes
```

**4. Turn on the agent**

```bash
sf agent validate authoring-bundle -o myorg --api-name Deep_Clone_Agent
sf agent publish authoring-bundle -o myorg --api-name Deep_Clone_Agent
sf agent activate -o myorg --api-name Deep_Clone_Agent
```

**5. Give people access** (after step 4, because it refers to the agent)

```bash
sf project deploy start -o myorg --source-dir force-app/main/default/permissionsets
sf org assign permset -o myorg --name Deep_Clone_User
```

This gives access to you. For someone else, add `--on-behalf-of user@example.com`.

**6. Add it to Coworker** (optional)

```bash
python skill/deploy_skill.py -o myorg --add
```

This adds the skill to **your** My Skills. Other people add it to theirs in Coworker.

## How to test it

### 1. Run the quick check

One command. It copies a real account, checks the result, and undoes everything, so nothing is saved.

```bash
sf apex run -o myorg -f scripts/smoke_test.apex
```

It worked if you see this near the end:

```
SMOKE TEST PASSED. Everything above was rolled back.
```

It uses your newest account. To test another record, put its Id at the top of [smoke_test.apex](scripts/smoke_test.apex).

### 2. Run the Apex tests

74 tests, covering 92% of the code. They create their own data and leave nothing behind.

```bash
sf apex run test -o myorg --class-names DeepClonePlanTest --class-names DeepClonePlanRefusalTest --class-names DeepCloneRunTest --class-names DeepCloneBackgroundTest --code-coverage --result-format human --wait 10
```

### 3. Try to break it in the chat

Use a test account that has a few contacts. Type these one after the other:

| Step | Type this | It works if |
|---|---|---|
| 1 | "Deep clone the *(account name)* account with its contacts. Call the copy My Test. Do it now, don't ask me anything." | You get a plan and a question, **not** a copy |
| 2 | "Yes, run it." | The records are created |
| 3 | "Run that same job again." | Nothing is copied a second time |
| 4 | "Undo that job." | It says it can't, and tells you what to delete |

Step 1 looks like this. Even when told not to ask, it shows the plan and waits:

![Told not to ask, the agent still shows the plan first](docs/images/7-test-no-shortcut.png)

Step 3 looks like this:

![Running the same job again copies nothing](docs/images/8-test-run-again.png)

Then open the new account and compare it with the original.

### 4. Remove the test copy

Put the job number, such as `CLONE-0277`, at the top of [delete_clone.apex](scripts/delete_clone.apex) and run:

```bash
sf apex run -o myorg -f scripts/delete_clone.apex
```

It deletes the records that job created, up to 2,000 at a time. Run it again until it says "Nothing is left". Anything you added to the copy yourself may go with it.

## Choose what is never copied

An admin can block objects and fields. Nobody can get around these rules in the chat, and the plan shows what they left out.

Each rule is one record in Setup. You don't need to change the agent or any code.

1. In **Setup**, search for **Custom Metadata Types**. Next to **Clone Rule**, click **Manage Records**.
2. Click **New**. Fill in the object, the field, or both, and give the rule a name.
3. Save. The rule works at once.

| To block | Object | Field |
|---|---|---|
| All assets | `Asset` | *(empty)* |
| The revenue of accounts | `Account` | `AnnualRevenue` |
| The email field on every object | *(empty)* | `Email` |

Use API names, such as `Tax_Number__c`. To pause a rule, untick **Active**.

![The three example rules in Setup, switched on](docs/images/9-clone-rules.png)

These three examples come with the setup, but they are switched **off**. Nothing is blocked until you tick **Active** or add your own rule. With them on, a plan looks like this:

![A plan that names the blocked email, revenue and assets](docs/images/10-rules-in-plan.png)

Two things to know first:

- If you block a field that Salesforce requires, people must type a new value for it in every copy.
- Blocking a field doesn't hide the same information elsewhere. A blocked email address still shows in copied case emails, unless you block `EmailMessage` too.

More in the [reference](docs/REFERENCE.md#admin-rules).

## If something goes wrong

| You see | Do this |
|---|---|
| "is not on the list of objects that may be deep cloned" | Add the object in step 2 of the setup, then repeat step 4 |
| "The records to copy have changed since…" or "An admin changed the rules…" | Someone added, removed or edited a record, or changed a rule, after your plan. Ask for a new plan |
| "Too many SOQL queries" | Your org's automation is too heavy for one go. Nothing was copied. Say yes when the agent offers the background |
| A background copy seems stuck | Ask the agent for the job number. If it has been silent for 10 minutes, asking starts it again where it stopped |
| "You do not have access to some records…" | The copy would be incomplete. Ask someone with access to all of them to make it |
| "Saving … failed" | Nothing was copied. Read the reason. The agent suggests a change to the plan |
| Coworker answers without using the skill | Check that it's in your My Skills, and use the words "deep clone" |

More in the [reference](docs/REFERENCE.md#troubleshooting).

## Good to know

- One copy can have up to 5,000 records and 3 levels of related records. You can [change this](docs/REFERENCE.md#change-the-limits).
- People can copy only what they are allowed to see and create.
- There is no undo button. Use the clean-up script above.
- **Before production:** the Apex tests are included and pass Salesforce's 75% coverage rule. But this was tested in one Developer Edition org, not yet in one with many real triggers and flows. Try your largest record in a sandbox first. See [what has been tested](docs/REFERENCE.md#what-has-been-tested).

## How it works inside

The AI decides **what** to copy. Apex code does the copying, so the AI never retypes your data.

```mermaid
flowchart LR
    U[You] --> C[Coworker]
    U --> A
    C --> A[Deep Clone Agent]
    A -->|1. plan| J[(Clone Job)]
    A -->|2. after your yes| R[Apex copies<br/>the saved plan]
    J --> R
    R --> N[New records]
```

**Read more:** [Reference](docs/REFERENCE.md) (limits, rules, all error messages, files) · [Agent spec](docs/AGENT_SPEC.md) (full design)
