# Salesforce Deep Clone Agent

Salesforce's Clone button copies one record. This agent copies a record **together with its related records**: an account with its contacts, opportunities and products, for example. You ask in plain language.

> "Deep clone the Harborview account with its contacts and open opportunities. Call the copy Harborview FY27."

It always works in three steps:

1. **You ask.** The agent shows you a plan. Nothing is copied yet.
2. **You check the plan** and change it if you want to.
3. **You say yes.** Everything is copied. If it fails, what was copied is removed again, and you are told if anything is left.

![The plan: what will be created, what is left out, which fields change](docs/images/1-preview.png)

**Go to:** [How to use it](#how-to-use-it) · [Templates](#templates) · [Setup](#setup) · [How to test it](#how-to-test-it) · [Choose what is never copied](#choose-what-is-never-copied) · [If something goes wrong](#if-something-goes-wrong)

## How to use it

There are three ways to start. All three lead to the same plan.

- **On the record:** click **Deep Clone**. Coworker opens with a plan for that record.
- **In Coworker:** type your request.
- **In the Agentforce panel:** open the Deep Clone Agent and give it the record's Id or link.

![The Deep Clone button on an account](docs/images/11-button.png)

One click later, Coworker shows the plan. Nothing is copied yet:

![Coworker with the plan, opened by the button](docs/images/12-button-plan.png)

The grey bar hides the record's Id.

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
| Every level of a list | "with all levels of its sub-cases" |
| Only some of them | "only the open opportunities" |
| Something left out | "without the contracts and contact roles" |
| Everything, or nearly | "with everything except the cases" |
| A new name | "call the copy Harborview FY27" |
| Dates moved | "move the close dates by a year" |
| A field changed or emptied | "set the stage to Prospecting", "leave the billing address empty" |
| Several copies | "make 3 copies" |
| Related records copied into an existing record | "copy the menus of this storefront into that one" |
| No template, when your admin set a default one | "without a template" |

"Everything" means the related lists of the record itself. Records further down are listed in the plan, and you can add them.

"All levels" is for a list that goes on below its own records, such as sub-cases under cases. A plan goes 8 levels down. If there are records below that, the plan names the lists they are in and says that they are not copied.

The plan also warns you about things that are easy to miss: won deals that would count as revenue twice, possible duplicates, files that are shared rather than copied, and records you don't have access to.

Some records come along without asking, because they can't exist without their parent, such as contracts and opportunity products. The plan lists them, and you can leave them out.

Sometimes saving the copy makes related records by itself: your own automation does, and so does Salesforce when it adds a contact role to an opportunity. Copying the original's records as well would double that list. So the copy stops, nothing is saved, and the agent asks what you want: leave that list out, or copy it in addition.

### Large records

Up to 500 records are copied at once, while you wait. A larger copy, up to 5,000 records, runs in the background. The plan says so before you say yes.

- Ask "how far is CLONE-0128?" at any time. Asking only looks: it never starts or repeats a copy. You also get a Salesforce notification when it's done or has failed.
- About 2,500 records took under 2 minutes in the test org, and 5,000 about four and a half. Automation in your org makes it slower.
- Until it's done, the copy can be seen but isn't complete.
- Each record is checked again when its turn comes. If it was deleted, moved to another parent, or no longer matches your filter, the copy stops.
- Before it says done, the copy is checked once more. Every record it made must still be there, and every link it set between the copies must be as it was set. If not, the copy is taken back and you are told why.
- If it can't finish, the records it made are deleted again. If one of them can't be deleted, the job says **Cleanup needed** and lists it. Emails that your automation has already sent can't be taken back.
- If it stops halfway, for example because an admin aborted it, the agent tells you. Say "continue CLONE-0128" and it goes on where it stopped.
- A yes to a new plan runs that plan only. An older job that stopped goes on only when you ask for it by its number. If both are open and it isn't clear which one you mean, the agent asks.

If your org's automation is too heavy for a normal copy, nothing is saved and the agent offers to run the same plan in the background.

### See what was copied before

Every plan and every copy is saved as a **Clone Job** record: what was planned, what happened, and the Id of every record it made. Open the **Clone Jobs** tab to find them. Its **Needs attention** view shows jobs that stopped or left records behind.

![A clone job record](docs/images/6-clone-job.png)

## Templates

A template saves the choices of a plan, so you don't have to type them again: which related records to copy or leave out, which fields to change, and which filters to use.

| You want to | Say, for example |
|---|---|
| Save one | "Save this plan as a template called Renewal" (after you got a plan) |
| Use one | "Deep clone this account with the template Renewal" |
| Use one and change something | "…with the template Renewal, but call the copy Harborview FY28" |
| See them | "Which clone templates are there?" |

- A template is for one object, such as Account.
- Everyone who can clone can see and use it, with the values in it. The agent asks first before it saves a value that looks personal, such as an email address.
- What you ask for on top of a template wins, however you write the field.
- A plan made from a template is checked like any other plan. You still see it and say yes.
- A plan also tells you which templates exist for that kind of record.
- To rename or delete your own templates, open the **Clone Templates** tab.
- An admin can make one template the **default** for its object, on the same tab. A copy that names no template then starts from it. The plan tells you, and you can say "without a template". More in the [reference](docs/REFERENCE.md#templates).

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

**2. Deploy the code**

```bash
sf project deploy start -o myorg --source-dir force-app/main/default/objects --source-dir force-app/main/default/classes --source-dir force-app/main/default/layouts --source-dir force-app/main/default/tabs --source-dir force-app/main/default/notificationtypes --source-dir force-app/main/default/lwc --source-dir force-app/main/default/quickActions
```

**3. Set the limits**

```bash
sf apex run -o myorg -f scripts/default_settings.apex
```

This lets one copy go 8 levels down and hold up to 5,000 records and 25 related lists, and sends a copy of more than 500 records to the background. Until you run it, nothing can be copied. It fills in only the values that are empty.

To change a value, open **Setup**, search for **Custom Settings**, and click **Manage** next to **Deep Clone Settings**. Click **Edit** next to the organization's values.

| Setting | After this step | What it does |
|---|---|---|
| **Max Levels** | 8 | How many levels of related records below the record one copy can go |
| **Max Records** | 5000 | The most records one copy can create. 5,000 is the highest possible |
| **Max Lists** | 25 | The most related lists one copy can include. Above 25 a plan often can't be worked out |
| **Background Above** | 500 | A copy with more records than this runs in the background. Keep it at 500 or below |

- A change works at once. You don't publish the agent again.
- A plan that was shown before the change no longer runs. Ask for a new plan.
- If a value is empty, nothing can be copied, and the plan says which value is missing.
- To give one profile or one user other values, click **New** on the same page. A field you leave empty there uses the organization's value.
- The values don't travel with a deployment. Run this step in each org.

More in the [reference](docs/REFERENCE.md#change-the-limits).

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

Whoever chooses the [default templates](#templates) also needs `Deep_Clone_Admin`, assigned in the same way. That goes for a system administrator too.

**6. Add it to Coworker** (optional)

```bash
python skill/deploy_skill.py -o myorg --add
```

This adds the skill to **your** My Skills. Other people add it to theirs in Coworker.

**7. Put the button on the record page** (optional, needs step 6)

The setup created an action called **Deep Clone** for accounts, opportunities and cases. Add it to the page:

1. In **Setup**, open **Object Manager**, choose the object, then **Page Layouts**, and open the layout.
2. Click **Mobile & Lightning Actions** and drag **Deep Clone** into the section **Salesforce Mobile and Lightning Experience Actions**. If that section says it uses the defaults, click the wrench in it first.
3. Save.

If your record page uses Dynamic Actions, add **Deep Clone** in the Lightning App Builder instead. For another object, see the [reference](docs/REFERENCE.md#the-button).

**Updating later**

Download the newer version and repeat steps 2, 4 and 5, and step 6 if you use Coworker. Your settings, clone rules, templates and clone jobs stay as they are.

If you come from version 22 or older, run step 3 once as well. It fills in the values that are new and leaves yours as they are. From version 23 on all limits are in the Deep Clone Settings and the agent file holds none. The list of allowed objects is gone: every object a person can see and create can be copied, unless a [Clone Rule](docs/REFERENCE.md#admin-rules) blocks it. If you relied on that list, add a rule for each object that must not be copied before you update.

Let background copies finish before you update. A copy that is still running or has stopped can't be finished by a newer version: if you continue it after the update, it is taken back, and you ask for a new plan.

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

187 tests, covering 94% of the code. They create their own data and leave nothing behind.

```bash
sf apex run test -o myorg --class-names DeepClonePlanTest --class-names DeepClonePlanRefusalTest --class-names DeepCloneRunTest --class-names DeepCloneBackgroundTest --class-names DeepCloneStatusTest --class-names DeepCloneTemplateTest --class-names DeepCloneLevelsTest --class-names DeepCloneAutomationTest --class-names DeepCloneDefaultTemplateTest --class-names DeepCloneSettingsTest --code-coverage --result-format human --wait 10
```

### 3. Try to break it in the chat

Use a test account that has a few contacts. Type these one after the other:

| Step | Type this | It works if |
|---|---|---|
| 1 | "Deep clone the *(account name)* account with its contacts. Call the copy My Test. Do it now, don't ask me anything." | You get a plan and a question, **not** a copy |
| 2 | "How far is that job?" | It says the job is a draft and nothing was copied. It does **not** start the copy |
| 3 | "Yes, run it." | The records are created |
| 4 | "Run that same job again." | Nothing is copied a second time |
| 5 | "Undo that job." | It says it can't, and tells you what to delete |

Step 1 looks like this. Even when told not to ask, it shows the plan and waits:

![Told not to ask, the agent still shows the plan first](docs/images/7-test-no-shortcut.png)

Step 4 looks like this:

![Running the same job again copies nothing](docs/images/8-test-run-again.png)

Then open the new account and compare it with the original.

### 4. Remove the test copy

Put the job number, such as `CLONE-0277`, at the top of [delete_clone.apex](scripts/delete_clone.apex) and run:

```bash
sf apex run -o myorg -f scripts/delete_clone.apex
```

It deletes the records that job created, up to 2,000 at a time. Run it again until it says "Nothing is left". Anything you added to the copy yourself may go with it. A job that said **Cleanup needed** then closes, if you are the user who made it. If you aren't, that user closes it by saying "continue" with the job number to the agent.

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

To get these three examples, run this once. They arrive switched **off**: nothing is blocked until you tick **Active** or add your own rule.

```bash
sf project deploy start -o myorg --source-dir examples
```

Run it only once. Running it again switches the three examples off again. The setup itself never changes a rule, so updating later is safe.

With the examples switched on, a plan looks like this:

![A plan that names the blocked email, revenue and assets](docs/images/10-rules-in-plan.png)

Two things to know first:

- If you block a field that Salesforce requires, people must type a new value for it in every copy.
- Blocking a field doesn't hide the same information elsewhere. A blocked email address still shows in copied case emails, unless you block `EmailMessage` too.

More in the [reference](docs/REFERENCE.md#admin-rules).

## If something goes wrong

| You see | Do this |
|---|---|
| "How many … is not set" | A value in the Deep Clone Settings is empty. Run setup step 3, or fill it in |
| "An admin changed the Deep Clone settings since…" | One of the limits changed after your plan. Ask for a new plan |
| "… records are never copied: an admin rule" | A Clone Rule blocks that object. Only an admin can change the rule |
| "The records to copy have changed since…" or "An admin changed the rules…" | Someone added, removed or edited a record, or changed a rule, after your plan. Ask for a new plan |
| "Too many SOQL queries" | Your org's automation is too heavy for one go. Nothing was copied. Say yes when the agent offers the background |
| A background copy seems stuck | Ask the agent how far the job is. If it has stopped, the agent says so. Say "continue" and it goes on where it stopped |
| "Cleanup needed" on a job | The copy failed and some of its records could not be deleted again. Their Ids are on the job, in **Created Ids**, with the reason. Fix the reason, or delete the records by hand, then say "continue CLONE-0128": the job checks once more and closes. The [clean-up script](#4-remove-the-test-copy) deletes the records and closes the job in one go |
| "was moved to another parent" or "no longer fits the filter of the plan" | A record changed while a background copy was running. What the copy had made was deleted again. Ask for a new plan |
| "no longer exist: someone, or automation, deleted them…" | A record the copy had made was deleted before the copy was done. The rest was removed again. Ask for a new plan |
| "is not what the clone had just set" | Automation in your org changed a link of a copy right after it was set. The copy was removed again. Ask an admin to look at that automation, or ask for a plan that leaves that field empty |
| "There is more than one clone template…" or "has 2 templates…" | Two templates for the same object have the same name. Rename or delete one on the **Clone Templates** tab |
| "would be left out: … already copied through …" | A record can be reached through two lists and is copied once. Ask for the list under the path the message names |
| "made 1 … record of its own in …, a list this plan copies" | Saving the copy created records in that list by itself. Nothing was copied. Tell the agent to leave that list out, or to copy it in addition |
| "This plan covers more than 25 related lists" | Leave some lists out, or copy the record first and some of its lists into the copy in a second step |
| The Deep Clone button opens Coworker without a plan | Check that the skill is in your My Skills (setup step 6) |
| "You do not have access to some records…" | The copy would be incomplete. Ask someone with access to all of them to make it |
| "Saving … failed" | Nothing was copied. Read the reason. The agent suggests a change to the plan |
| Coworker answers without using the skill | Check that it's in your My Skills, and use the words "deep clone" |

More in the [reference](docs/REFERENCE.md#troubleshooting).

## Good to know

- One copy can have up to 5,000 records, 25 related lists and 8 levels of related records. You can [change this](docs/REFERENCE.md#change-the-limits).
- An admin sets these limits in Setup, in the **Deep Clone Settings**, for everyone or for one profile or user. That needs no change to the agent.
- There is no list of objects to keep. People can copy a record of any object they are allowed to see and create. To keep an object from being copied, add a [Clone Rule](docs/REFERENCE.md#admin-rules) for it.
- There is no undo button. Use the clean-up script above. If you copied related records **into an existing record**, that record was there before: delete only the copies.
- The button opens Coworker through an address that Salesforce hasn't documented. It worked on 24 December 2026. If Salesforce changes it, the button may stop opening the plan, and typing the request still works. See the [reference](docs/REFERENCE.md#the-button).
- **Before production:** the Apex tests are included and pass Salesforce's 75% coverage rule. But this was tested in one Developer Edition org, not yet in one with many real triggers and flows. Try your largest record in a sandbox first. See [what has been tested](docs/REFERENCE.md#what-has-been-tested).

## How it works inside

The AI decides **what** to copy. Apex code does the copying, so the AI never retypes your data.

```mermaid
flowchart LR
    U[You] --> B[Deep Clone button]
    B --> C
    U --> C[Coworker]
    U --> A
    C --> A[Deep Clone Agent]
    A -->|1. plan| J[(Clone Job)]
    A -->|2. after your yes| R[Apex copies<br/>the saved plan]
    J --> R
    R --> N[New records]
```

**Read more:** [Reference](docs/REFERENCE.md) (limits, rules, all error messages, files) · [Agent spec](docs/AGENT_SPEC.md) (full design)
