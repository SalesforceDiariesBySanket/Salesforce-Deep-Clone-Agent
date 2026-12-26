/** Saved selections: saving one from a previewed plan, and what a preview makes of one. */
@isTest
private class DeepCloneTemplateTest {

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static DeepClonePreview.Request plan() {
        return DeepCloneTestData.request([SELECT Id FROM Account WHERE Name = 'Clone Source'].Id);
    }

    /** Contacts, a new name, no description. */
    private static DeepClonePreview.Request renewal() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.setFields = 'Name={value} (Renewal)';
        q.clearFields = 'Description';
        return q;
    }

    /** Previews a plan and saves it as a template. */
    private static void makeTemplate(String name, DeepClonePreview.Request q) {
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        DeepCloneTemplate.Response r = DeepCloneTestData.saveTemplate(p.jobNumber, name, false);
        Assert.isTrue(r.ok, r.message);
    }

    private static DeepClonePreview.Response previewWith(String template, DeepClonePreview.Request q) {
        q.template = template;
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        return r;
    }

    @isTest
    static void shouldNameTheTemplates_WhenAPreviewUsesNone() {
        makeTemplate('Renewal', renewal());
        Test.startTest();
        DeepClonePreview.Response plain = DeepCloneTestData.preview(plan());
        DeepClonePreview.Request q = plan();
        q.template = 'Renewal';
        DeepClonePreview.Response templated = DeepCloneTestData.preview(q);
        Test.stopTest();
        Assert.isTrue(plain.summary.contains('Saved templates for Account: "Renewal"'), plain.summary);
        Assert.isFalse(templated.summary.contains('Saved templates for'), templated.summary);
    }

    // ---- saving -----------------------------------------------------------------------------

    @isTest
    static void shouldKeepTheSelections_WhenAPlanIsSaved() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(renewal());
        Test.startTest();
        DeepCloneTemplate.Response r = DeepCloneTestData.saveTemplate(p.jobNumber, 'Renewal', false);
        Test.stopTest();
        Assert.isTrue(r.ok, r.message);
        Assert.isTrue(r.message.contains('copies also Contacts'), r.message);
        Assert.isTrue(r.message.contains('sets name to {value} (Renewal)'), r.message);
        Assert.isTrue(r.message.contains('Everyone who can use the Deep Clone Agent can see and use this template'), 'A template is shared, and the answer says so: ' + r.message);
        Clone_Template__c saved = [SELECT Object__c, Plan__c, OwnerId FROM Clone_Template__c WHERE Name = 'Renewal' WITH SYSTEM_MODE];
        Assert.areEqual('Account', saved.Object__c, 'A template is for one object.');
        Assert.areEqual(UserInfo.getUserId(), saved.OwnerId, 'It belongs to the user who saved it.');
        Assert.isFalse(saved.Plan__c.contains('sourceRecord') || saved.Plan__c.contains('maxRecords'), 'No record and no limits: ' + saved.Plan__c);
    }

    @isTest
    static void shouldKeepEverythingAsEverything_WhenThePlanAskedForAll() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'all';
        q.excludeChildren = 'Cases';
        Test.startTest();
        makeTemplate('Whole account', q);
        Test.stopTest();
        String saved = [SELECT Plan__c FROM Clone_Template__c WITH SYSTEM_MODE].Plan__c;
        Assert.isTrue(saved.contains('"includeChildren":"all"'), 'Not the lists this one account happens to have: ' + saved);
    }

    @isTest
    static void shouldAskBeforeReplacing_WhenTheUserHasThatName() {
        makeTemplate('Renewal', renewal());
        DeepClonePreview.Request other = plan();
        other.includeChildren = 'Opportunities';
        DeepClonePreview.Response p = DeepCloneTestData.preview(other);
        Test.startTest();
        DeepCloneTemplate.Response asked = DeepCloneTestData.saveTemplate(p.jobNumber, 'renewal', false);
        String before = [SELECT Plan__c FROM Clone_Template__c WITH SYSTEM_MODE].Plan__c;
        DeepCloneTemplate.Response replaced = DeepCloneTestData.saveTemplate(p.jobNumber, 'renewal', true);
        Test.stopTest();
        Assert.isFalse(asked.ok, asked.message);
        Assert.isTrue(asked.message.contains('already has a template'), asked.message);
        Assert.isTrue(before.contains('Contacts'), 'Nothing changed before the user agreed: ' + before);
        Assert.isTrue(replaced.ok && replaced.message.contains('was replaced'), replaced.message);
        Assert.isTrue([SELECT Plan__c FROM Clone_Template__c WITH SYSTEM_MODE].Plan__c.contains('Opportunities'), 'One template, with the new selections.');
    }

    @isTest
    static void shouldRefuse_WhenTheNameBelongsToSomeoneElse() {
        makeTemplate('Renewal', renewal());
        User u = DeepCloneTestData.standardUser();
        DeepClonePreview.Request q = plan();
        q.setFields = 'Name=Mine';
        update new Account(Id = q.sourceRecord, OwnerId = u.Id);
        DeepCloneTemplate.Response r;
        System.runAs(u) {
            DeepClonePreview.Response p = DeepCloneTestData.preview(q);
            Assert.isTrue(p.ok, p.summary);
            Test.startTest();
            r = DeepCloneTestData.saveTemplate(p.jobNumber, 'Renewal', true);
            Test.stopTest();
        }
        Assert.isFalse(r.ok, r.message);
        Assert.isTrue(r.message.contains('belongs to'), r.message);
        Assert.areEqual(1, [SELECT COUNT() FROM Clone_Template__c WITH SYSTEM_MODE], 'Nobody replaces the template of another user.');
    }

    @isTest
    static void shouldRefuse_WhenThereIsNothingToSave() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        Test.startTest();
        DeepCloneTemplate.Response plain = DeepCloneTestData.saveTemplate(p.jobNumber, 'Plain', false);
        DeepCloneTemplate.Response noName = DeepCloneTestData.saveTemplate(p.jobNumber, ' ', false);
        DeepCloneTemplate.Response noJob = DeepCloneTestData.saveTemplate('CLONE-999999', 'Renewal', false);
        Test.stopTest();
        Assert.isTrue(plain.message.contains('copies only what is copied by default'), plain.message);
        Assert.isTrue(noName.message.contains('Give the template a name'), noName.message);
        Assert.isTrue(noJob.message.contains('There is no clone job'), noJob.message);
        Assert.areEqual(0, [SELECT COUNT() FROM Clone_Template__c WITH SYSTEM_MODE], 'Nothing was saved.');
    }

    @isTest
    static void shouldRefuseTheName_WhenItIsTheWordForNoTemplate() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(renewal());
        Test.startTest();
        DeepCloneTemplate.Response r = DeepCloneTestData.saveTemplate(p.jobNumber, 'None', false);
        Test.stopTest();
        Assert.isFalse(r.ok, r.message);
        Assert.isTrue(r.message.contains('in a clone request that word asks for no template'), r.message);
        Assert.areEqual(0, [SELECT COUNT() FROM Clone_Template__c WITH SYSTEM_MODE], 'Nothing was saved.');
    }

    // ---- listing ----------------------------------------------------------------------------

    @isTest
    static void shouldSayWhatEachTemplateHolds_WhenTheyAreListed() {
        makeTemplate('Renewal', renewal());
        Test.startTest();
        DeepCloneTemplate.Response byRecord = DeepCloneTestData.listTemplates(plan().sourceRecord);
        DeepCloneTemplate.Response forCases = DeepCloneTestData.listTemplates('Case');
        DeepCloneTemplate.Request wrong = new DeepCloneTemplate.Request();
        wrong.operation = 'delete';
        DeepCloneTemplate.Response refused = DeepCloneTemplate.handle(new List<DeepCloneTemplate.Request>{ wrong })[0];
        Test.stopTest();
        Assert.isTrue(byRecord.ok, byRecord.message);
        Assert.isTrue(byRecord.message.contains('"Renewal" for Account'), byRecord.message);
        Assert.isTrue(byRecord.message.contains('copies also Contacts'), byRecord.message);
        Assert.isTrue(forCases.message.contains('There are no clone templates for Case yet'), forCases.message);
        Assert.isFalse(refused.ok, 'A template is not deleted through the agent: ' + refused.message);
    }

    // ---- using ------------------------------------------------------------------------------

    @isTest
    static void shouldCopyWhatTheTemplateSays_WhenAPreviewNamesIt() {
        makeTemplate('Renewal', renewal());
        DeepClonePreview.Response p = previewWith('renewal', plan());
        Assert.isTrue(p.ok, p.summary);
        Assert.isTrue(p.summary.contains('Template: "Renewal"'), p.summary);
        Assert.isTrue(p.summary.contains('Contacts (Contact): 2 [requested]'), p.summary);
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Assert.areEqual('Done', r.status, r.resultMessage);
        Account copy = [SELECT Name, Description, (SELECT Id FROM Contacts) FROM Account WHERE Id = :r.newRecordId];
        Assert.areEqual('Clone Source (Renewal)', copy.Name, 'The template renames the copy.');
        Assert.isNull(copy.Description, 'The template leaves the description out.');
        Assert.areEqual(2, copy.Contacts.size(), 'The template copies the contacts.');
    }

    @isTest
    static void shouldLetTheRequestWin_WhenItDisagreesWithTheTemplate() {
        DeepClonePreview.Request t = renewal();
        t.includeChildren = 'Contacts, Opportunities';
        makeTemplate('Renewal', t);
        DeepClonePreview.Request q = plan();
        q.excludeChildren = 'Opportunities';
        q.setFields = 'Name=Another name';
        q.includeChildren = 'Cases';
        DeepClonePreview.Response p = previewWith('Renewal', q);
        Assert.isTrue(p.ok, p.summary);
        Assert.isFalse(p.summary.contains('Opportunities (Opportunity): 2 [requested]'), 'Left out by the request: ' + p.summary);
        Assert.isTrue(p.summary.contains('Contacts (Contact): 2 [requested]'), 'From the template: ' + p.summary);
        Assert.isTrue(p.summary.contains('Cases (Case): 2 [requested]'), 'Added by the request: ' + p.summary);
        Assert.isTrue(p.summary.contains('Name is set to: Another name'), 'The name of the request: ' + p.summary);
    }

    @isTest
    static void shouldLetTheRequestWin_WhenItNamesTheObjectAndTheTemplateDoesNot() {
        makeTemplate('Renewal', renewal());
        DeepClonePreview.Request q = plan();
        q.setFields = 'Account.Name=FY28';
        DeepClonePreview.Response p = previewWith('Renewal', q);
        Assert.isTrue(p.ok, p.summary);
        Assert.isFalse(p.summary.contains('(Renewal)'), 'The name of the template is gone from the plan: ' + p.summary);
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Assert.areEqual('Done', r.status, r.resultMessage);
        Account copy = [SELECT Name, Description FROM Account WHERE Id = :r.newRecordId];
        Assert.areEqual('FY28', copy.Name, 'Account > Name is the name of this account too, so the request wins.');
        Assert.isNull(copy.Description, 'What the request did not speak about stays as the template says.');
    }

    @isTest
    static void shouldLetTheRequestWin_WhenItNamesTheListAndTheTemplateTheObject() {
        DeepClonePreview.Request t = plan();
        t.includeChildren = 'Contacts';
        t.setFields = 'Contact.Description=Renewal';
        makeTemplate('Renewal', t);
        DeepClonePreview.Request q = plan();
        q.clearFields = 'Contacts.Description';
        DeepClonePreview.Response p = previewWith('Renewal', q);
        Assert.isTrue(p.ok, p.summary);
        Assert.isTrue(p.summary.contains('Description is left empty (requested)'), 'The plan shows what the request asked for: ' + p.summary);
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Assert.areEqual('Done', r.status, r.resultMessage);
        List<Contact> copies = [SELECT Description FROM Contact WHERE AccountId = :r.newRecordId];
        Assert.areEqual(2, copies.size(), 'The template still copies both contacts.');
        for (Contact c : copies) { Assert.isNull(c.Description, 'Contacts > Description and Contact > Description are the same field.'); }
    }

    @isTest
    static void shouldKeepTheTemplateForOtherRecords_WhenTheRequestIsAboutTheRecordItself() {
        DeepClonePreview.Request t = plan();
        DeepCloneTestData.save(new List<SObject>{ new Account(Name = 'Clone Branch', ParentId = t.sourceRecord) });
        t.includeChildren = 'ChildAccounts';
        t.setFields = 'Account.Description=From the template';
        makeTemplate('Branches', t);
        DeepClonePreview.Request q = plan();
        q.setFields = 'Description=Only this one';
        DeepClonePreview.Response p = previewWith('Branches', q);
        Assert.isTrue(p.ok, p.summary);
        Assert.isTrue(p.summary.contains('the record itself > Description is set to: Only this one'), p.summary);
        Assert.isTrue(p.summary.contains('Account (all 2) other than the record itself > Description is set to: From the template'), 'The plan says where each rule holds: ' + p.summary);
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Assert.areEqual('Done', r.status, r.resultMessage);
        Assert.areEqual('Only this one', [SELECT Description FROM Account WHERE Id = :r.newRecordId].Description, 'What is said about the record itself holds there.');
        Assert.areEqual('From the template', [SELECT Description FROM Account WHERE ParentId = :r.newRecordId].Description, 'The account below it follows the template.');
    }

    @isTest
    static void shouldRefuse_WhenTwoTemplatesHaveTheName() {
        makeTemplate('Renewal', renewal());
        // Saving refuses a name that is taken. A rename on the Clone Templates tab can still make two of them.
        insert as system new Clone_Template__c(Name = 'Renewal', Object__c = 'Account', Plan__c = '{"includeChildren":"Cases"}');
        DeepClonePreview.Response p = previewWith('Renewal', plan());
        Assert.isFalse(p.ok, 'Nobody can tell which one is meant, so nothing is guessed: ' + p.summary);
        Assert.isTrue(p.summary.contains('more than one clone template "Renewal" for Account'), p.summary);
        Assert.areEqual(1, [SELECT COUNT() FROM Clone_Job__c WITH SYSTEM_MODE], 'Only the job the first template was saved from.');
    }

    @isTest
    static void shouldLeaveARuleOut_WhenItHasNothingToChangeHere() {
        DeepClonePreview.Request t = plan();
        t.includeChildren = 'Opportunities';
        t.setFields = 'Opportunity.CloseDate=+365d';
        makeTemplate('Next year', t);
        DeepClonePreview.Request q = plan();
        q.excludeChildren = 'Opportunities';
        DeepClonePreview.Response p = previewWith('Next year', q);
        Assert.isTrue(p.ok, 'A template is used on many records, so this is a line and not a refusal: ' + p.summary);
        Assert.isTrue(p.summary.contains('has nothing to change in this clone and is left out'), p.summary);
    }

    @isTest
    static void shouldNameTheTemplates_WhenTheNameIsUnknown() {
        makeTemplate('Renewal', renewal());
        DeepClonePreview.Response p = previewWith('Renewl', plan());
        Assert.isFalse(p.ok, p.summary);
        Assert.isTrue(p.summary.contains('There is no clone template "Renewl" for Account'), p.summary);
        Assert.isTrue(p.summary.contains('"Renewal"'), 'The names that exist help to pick the right one: ' + p.summary);
        Assert.areEqual(1, [SELECT COUNT() FROM Clone_Job__c WITH SYSTEM_MODE], 'Only the job the template was saved from.');
    }

    @isTest
    static void shouldRefuse_WhenTheTemplateOrTheRequestCannotBeRead() {
        insert as system new Clone_Template__c(Name = 'Broken', Object__c = 'Account', Plan__c = 'not a plan');
        makeTemplate('Renewal', renewal());
        DeepClonePreview.Request q = plan();
        q.setFields = 'no pair here';
        Test.startTest();
        q.template = 'Broken';
        DeepClonePreview.Response broken = DeepCloneTestData.preview(q);
        q.template = 'Renewal';
        DeepClonePreview.Response wrongRequest = DeepCloneTestData.preview(q);
        String listed = DeepCloneTestData.listTemplates('Account').message;
        Test.stopTest();
        Assert.isFalse(broken.ok, broken.summary);
        Assert.isTrue(broken.summary.contains('cannot be read'), broken.summary);
        Assert.isFalse(wrongRequest.ok, wrongRequest.summary);
        Assert.isTrue(wrongRequest.summary.contains('is not a name=value pair'), wrongRequest.summary);
        Assert.isTrue(listed.contains('"Broken" for Account') && listed.contains('cannot be read'), listed);
    }

    // ---- a template saved from a plan that used a template -----------------------------------

    @isTest
    static void shouldKeepTheNameOfThePlan_WhenItIsSavedAsAnotherTemplate() {
        DeepClonePreview.Request base = plan();
        base.setFields = 'Name=Old';
        makeTemplate('Base plan', base);
        DeepClonePreview.Request changed = plan();
        changed.template = 'Base plan';
        changed.setFields = 'Account.Name=FY28';
        DeepClonePreview.Response p = DeepCloneTestData.preview(changed);
        Assert.isTrue(p.ok, p.summary);
        Assert.isTrue(p.summary.contains('Name is set to: FY28'), p.summary);
        DeepCloneTemplate.Response saved = DeepCloneTestData.saveTemplate(p.jobNumber, 'Derived plan', false);
        Assert.isTrue(saved.ok, saved.message);
        Assert.isFalse(saved.message.contains('Old'), 'The value that the plan replaced is not part of the template: ' + saved.message);
        DeepClonePreview.Request again = plan();
        again.template = 'Derived plan';
        Test.startTest();
        Id copyId = DeepCloneTestData.cloneIt(again);
        Test.stopTest();
        Assert.areEqual('FY28', [SELECT Name FROM Account WHERE Id = :copyId].Name, 'The template gives the name its plan showed, not the one that plan had replaced.');
    }

    @isTest
    static void shouldKeepAFieldEmpty_WhenThePlanIsSavedAsAnotherTemplate() {
        DeepClonePreview.Request base = plan();
        base.includeChildren = 'Contacts';
        base.setFields = 'Contact.Description=Old';
        makeTemplate('Base plan', base);
        DeepClonePreview.Request changed = plan();
        changed.template = 'Base plan';
        changed.clearFields = 'Contacts.Description';
        DeepClonePreview.Response p = DeepCloneTestData.preview(changed);
        Assert.isTrue(p.ok, p.summary);
        Assert.isTrue(p.summary.contains('Description is left empty (requested)'), p.summary);
        DeepCloneTemplate.Response saved = DeepCloneTestData.saveTemplate(p.jobNumber, 'Derived plan', false);
        Assert.isTrue(saved.ok, saved.message);
        DeepClonePreview.Request again = plan();
        again.template = 'Derived plan';
        Test.startTest();
        Id copyId = DeepCloneTestData.cloneIt(again);
        Test.stopTest();
        List<Contact> copies = [SELECT Description FROM Contact WHERE AccountId = :copyId];
        Assert.areEqual(2, copies.size(), 'The template still copies both contacts.');
        for (Contact c : copies) { Assert.isNull(c.Description, 'What the plan left empty stays empty.'); }
    }

    /** The template empties the address of the record itself. The request gives every account a city. */
    private static DeepClonePreview.Response previewACityInAnEmptiedAddress() {
        DeepClonePreview.Request base = plan();
        update new Account(Id = base.sourceRecord, BillingStreet = '1 Main Street', BillingCity = 'Mumbai');
        base.clearFields = 'BillingAddress';
        makeTemplate('Base plan', base);
        DeepClonePreview.Request changed = plan();
        changed.template = 'Base plan';
        changed.setFields = 'Account.BillingCity=Pune';
        DeepClonePreview.Response p = DeepCloneTestData.preview(changed);
        Assert.isTrue(p.ok, p.summary);
        Assert.isTrue(p.summary.contains('BillingCity is set to: Pune'), p.summary);
        return p;
    }

    private static void assertACityInAnEmptiedAddress(Id copyId) {
        Account copy = [SELECT BillingCity, BillingStreet FROM Account WHERE Id = :copyId];
        Assert.areEqual('Pune', copy.BillingCity, 'The city of the request is not lost to the rule that empties the address around it.');
        Assert.isNull(copy.BillingStreet, 'The rest of the address stays empty.');
    }

    @isTest
    static void shouldGiveTheValueOfTheRequest_WhenTheTemplateEmptiesTheAddressAroundIt() {
        DeepClonePreview.Response p = previewACityInAnEmptiedAddress();
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Test.stopTest();
        Assert.areEqual('Done', r.status, r.resultMessage);
        assertACityInAnEmptiedAddress((Id) r.newRecordId);
    }

    @isTest
    static void shouldKeepAValueInAnEmptiedAddress_WhenThePlanIsSavedAsAnotherTemplate() {
        DeepClonePreview.Response p = previewACityInAnEmptiedAddress();
        DeepCloneTemplate.Response saved = DeepCloneTestData.saveTemplate(p.jobNumber, 'Derived plan', false);
        Assert.isTrue(saved.ok, saved.message);
        DeepClonePreview.Request again = plan();
        again.template = 'Derived plan';
        Test.startTest();
        Id copyId = DeepCloneTestData.cloneIt(again);
        Test.stopTest();
        assertACityInAnEmptiedAddress(copyId);
    }

    @isTest
    static void shouldReplaceNothing_WhenTheUserHasTwoTemplatesOfThatName() {
        makeTemplate('Renewal', renewal());
        // Saving refuses a name that is taken. A rename on the Clone Templates tab can still make two of them.
        insert as system new Clone_Template__c(Name = 'Renewal', Object__c = 'Account', Plan__c = '{"includeChildren":"Cases"}');
        Map<Id, Clone_Template__c> before = new Map<Id, Clone_Template__c>([SELECT Id, Plan__c FROM Clone_Template__c WHERE Name = 'Renewal' WITH SYSTEM_MODE]);
        Assert.areEqual(2, before.size(), 'Two templates of one name, both the user\'s own.');
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Opportunities';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        Test.startTest();
        DeepCloneTemplate.Response answer = DeepCloneTestData.saveTemplate(p.jobNumber, 'Renewal', true);
        Test.stopTest();
        Assert.isFalse(answer.ok, answer.message);
        Assert.isTrue(answer.message.contains('has 2 templates "Renewal" for Account'), answer.message);
        List<Clone_Template__c> now = [SELECT Id, Plan__c FROM Clone_Template__c WITH SYSTEM_MODE];
        Assert.areEqual(2, now.size(), 'No template was added.');
        for (Clone_Template__c t : now) { Assert.areEqual(before.get(t.Id).Plan__c, t.Plan__c, 'Neither of the two was changed.'); }
    }
}
