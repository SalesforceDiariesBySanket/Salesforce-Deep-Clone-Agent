/** Records that Salesforce or the org's automation makes when a record is saved, in a list the plan copies as well. */
@isTest
private class DeepCloneAutomationTest {

    /** The open deal of the account has one contact role, for Bob Worker. */
    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
        insert new OpportunityContactRole(OpportunityId = deal().Id, ContactId = contact('Worker').Id);
    }

    private static Opportunity deal() {
        return [SELECT Id FROM Opportunity WHERE Name = 'Open deal'];
    }

    private static Contact contact(String lastName) {
        return [SELECT Id FROM Contact WHERE LastName = :lastName];
    }

    /**
     * A deal that names its first contact gets a contact role for that contact from Salesforce itself, the
     * moment it is saved. That stands in for automation here: it needs no trigger and works in every org.
     * The plan copies the deal and, by default, its contact role.
     */
    private static DeepClonePreview.Request plan() {
        DeepClonePreview.Request q = DeepCloneTestData.request(deal().Id);
        q.setFields = 'Name=Deal copy; ContactId=' + contact('Boss').Id;
        return q;
    }

    private static DeepCloneRun.Response cloneIt(DeepClonePreview.Request q) {
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Test.stopTest();
        return r;
    }

    private static Integer rolesOfTheCopy() {
        return [SELECT COUNT() FROM OpportunityContactRole WHERE Opportunity.Name = 'Deal copy'];
    }

    @isTest
    static void shouldStop_WhenSavingTheRecordFilledAListThePlanCopies() {
        DeepCloneRun.Response r = cloneIt(plan());
        Assert.areEqual('Failed', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('made 1 OpportunityContactRole record of its own in "OpportunityContactRoles"'), r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('acceptAutomation'), 'The answer says how to go on: ' + r.resultMessage);
        Assert.areEqual(0, [SELECT COUNT() FROM Opportunity WHERE Name = 'Deal copy'], 'Nothing was saved.');
        Assert.areEqual(1, [SELECT COUNT() FROM OpportunityContactRole], 'Only the role of the source is there.');
    }

    @isTest
    static void shouldCopyTheListOnTop_WhenThePlanAcceptsTheAutomation() {
        DeepClonePreview.Request q = plan();
        q.acceptAutomation = 'OpportunityContactRoles';
        DeepCloneRun.Response r = cloneIt(q);
        Assert.areEqual('Done', r.status, r.resultMessage);
        Assert.areEqual(2, rolesOfTheCopy(), 'The role Salesforce made for Ann, and the copy of the role of Bob.');
    }

    @isTest
    static void shouldSayWhichListIsAccepted_WhenThePlanIsShown() {
        DeepClonePreview.Request q = plan();
        q.acceptAutomation = 'OpportunityContactRoles';
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        Assert.isTrue(r.ok, r.summary);
        Assert.isTrue(r.summary.contains('OpportunityContactRoles (OpportunityContactRole): 1 [included by default, can be left out] [copied although automation makes records here]'), r.summary);
    }

    @isTest
    static void shouldKeepWhatAutomationMade_WhenTheListIsLeftOut() {
        DeepClonePreview.Request q = plan();
        q.excludeChildren = 'OpportunityContactRoles';
        DeepCloneRun.Response r = cloneIt(q);
        Assert.areEqual('Done', r.status, r.resultMessage);
        Assert.areEqual(1, rolesOfTheCopy(), 'Only the role Salesforce made.');
    }

    @isTest
    static void shouldNotCount_WhatHangsUnderTheRecordChildrenAreCopiedInto() {
        Account target = new Account(Name = 'Clone Target');
        DeepCloneTestData.save(new List<SObject>{ target });
        DeepCloneTestData.save(new List<SObject>{ new Contact(LastName = 'Resident', AccountId = target.Id) });
        DeepClonePreview.Request q = DeepCloneTestData.request([SELECT Id FROM Account WHERE Name = 'Clone Source'].Id);
        q.includeChildren = 'Contacts';
        q.targetParent = target.Id;
        DeepCloneRun.Response r = cloneIt(q);
        Assert.areEqual('Done', r.status, 'A record that was there before may have children: ' + r.resultMessage);
        Assert.areEqual(3, [SELECT COUNT() FROM Contact WHERE AccountId = :target.Id], 'The contact that was there, and the two copies.');
    }

    @isTest
    static void shouldNotCount_TheTaskSalesforceMakesForACopiedEmail() {
        Case source = [SELECT Id FROM Case WHERE Subject = 'Parent case'];
        insert new EmailMessage(ParentId = source.Id, Subject = 'Hello', FromAddress = 'a@example.com', ToAddress = 'b@example.com', Status = '1', Incoming = true);
        insert new Task(WhatId = source.Id, Subject = 'Call back');
        DeepClonePreview.Request q = DeepCloneTestData.request(source.Id);
        q.includeChildren = 'EmailMessages, Tasks';
        DeepCloneRun.Response r = cloneIt(q);
        Assert.areEqual('Done', r.status, r.resultMessage);
        Assert.areEqual(1, [SELECT COUNT() FROM EmailMessage WHERE ParentId = :r.newRecordId], 'The email is copied.');
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :r.newRecordId AND Subject = 'Call back'], 'And so is the task that belongs to no email.');
    }

    @isTest
    static void shouldWarn_WhenTheAcceptedNameIsNoList() {
        DeepClonePreview.Request q = plan();
        q.acceptAutomation = 'Spaceships';
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        Assert.isTrue(r.ok, r.summary);
        Assert.isTrue(r.summary.contains('acceptAutomation names "spaceships", which is not a child relationship path'), r.summary);
    }

    @isTest
    static void shouldKeepTheAcceptedList_WhenThePlanIsSavedAsATemplate() {
        DeepClonePreview.Request q = plan();
        q.acceptAutomation = 'OpportunityContactRoles';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        DeepCloneTemplate.Response saved = DeepCloneTestData.saveTemplate(p.jobNumber, 'Deal with roles', false);
        Assert.isTrue(saved.ok && saved.message.contains('although automation makes records there'), saved.message);
        DeepClonePreview.Request again = DeepCloneTestData.request(q.sourceRecord);
        again.template = 'Deal with roles';
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(again);
        Test.stopTest();
        Assert.isTrue(r.ok, r.summary);
        Assert.isTrue(r.summary.contains('[copied although automation makes records here]'), 'The template brings the acceptance with it: ' + r.summary);
    }
}
