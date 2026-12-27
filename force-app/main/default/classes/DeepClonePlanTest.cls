/** What a preview offers and warns about, and the admin rules. */
@isTest
private class DeepClonePlanTest {

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static Id sourceId() {
        return [SELECT Id FROM Account WHERE Name = 'Clone Source'].Id;
    }

    private static DeepClonePreview.Request plan() {
        return DeepCloneTestData.request(sourceId());
    }

    private static DeepClonePreview.Response preview(DeepClonePreview.Request q) {
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        return r;
    }

    private static void assertRefused(DeepClonePreview.Request q, String reason) {
        DeepClonePreview.Response r = preview(q);
        Assert.isFalse(r.ok, 'The plan should be refused: ' + r.summary);
        Assert.areEqual('', r.jobNumber, 'A refused plan has no job.');
        Assert.isTrue(r.summary.contains(reason), 'Expected "' + reason + '" in: ' + r.summary);
        Assert.areEqual(0, [SELECT COUNT() FROM Clone_Job__c WITH SYSTEM_MODE], 'A refused plan saves nothing.');
    }

    private static void assertSays(DeepClonePreview.Response r, String text) {
        Assert.isTrue(r.ok, r.summary);
        Assert.isTrue(r.summary.contains(text), 'Expected "' + text + '" in: ' + r.summary);
    }

    private static void assertSilentAbout(DeepClonePreview.Response r, String text) {
        Assert.isTrue(r.ok, r.summary);
        Assert.isFalse(r.summary.contains(text), 'Did not expect "' + text + '" in: ' + r.summary);
    }

    // ---- what is copied ---------------------------------------------------------------------

    @isTest
    static void shouldOfferOtherLists_WhenOnlyTheRecordIsAskedFor() {
        DeepClonePreview.Response r = preview(plan());
        assertSays(r, 'Contacts (Contact): 2 records');
        Assert.areEqual(1, r.recordCount, 'Only the account itself.');
        Clone_Job__c job = [SELECT Name, Status__c, Source_Id__c FROM Clone_Job__c WITH SYSTEM_MODE];
        Assert.areEqual('Draft', job.Status__c, 'A preview copies nothing.');
        Assert.areEqual(r.jobNumber, job.Name, 'The answer names the saved job.');
        Assert.areEqual(1, [SELECT COUNT() FROM Account], 'A preview creates no account.');
    }

    @isTest
    static void shouldCopyEveryListButOne_WhenEverythingExceptCases() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'all';
        q.excludeChildren = 'Cases';
        DeepClonePreview.Response r = preview(q);
        // With everything asked for, a list of the plan is its name and its number, and the line ends there.
        assertSays(r, '- Contacts (Contact): 2\n');
        assertSays(r, '- Opportunities (Opportunity): 2\n');
        assertSilentAbout(r, '- Cases (Case): 2\n');
        assertSays(r, 'NOT copied, because the request leaves them out:\n- Cases (Case): 2 records');
        String saved = [SELECT Plan__c FROM Clone_Job__c WITH SYSTEM_MODE].Plan__c;
        Assert.isTrue(saved.contains('contacts'), 'The saved plan names the lists the user saw: ' + saved);
    }

    @isTest
    static void shouldCopyTheList_WhenOnlyAFilterNamesIt() {
        DeepClonePreview.Request q = plan();
        q.childFilters = 'Opportunities=IsClosed = false';
        assertSays(preview(q), '- Opportunities (Opportunity): 1 [requested] [filter: IsClosed = false; NOT copied because they do not fit: 1]');
    }

    @isTest
    static void shouldLeaveOutByEnding_WhenNameIsNotExact() {
        Id opportunityId = [SELECT Id FROM Opportunity WHERE Name = 'Open deal'].Id;
        insert new OpportunityContactRole(OpportunityId = opportunityId, ContactId = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id);
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts, Opportunities';
        q.excludeChildren = 'contact roles';
        assertSilentAbout(preview(q), 'OpportunityContactRole): 1 [included');
    }

    @isTest
    static void shouldWarnAboutLookalike_WhenAnEmptyListIsLeftOut() {
        Id opportunityId = [SELECT Id FROM Opportunity WHERE Name = 'Open deal'].Id;
        insert new OpportunityContactRole(OpportunityId = opportunityId, ContactId = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id);
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.excludeChildren = 'AccountContactRoles';
        assertSays(preview(q), 'is still copied');
    }

    @isTest
    static void shouldSayWhatWasNotChecked_WhenEverythingCannotBeLookedAt() {
        DeepClonePlan.walkBudget = -1;   // no room to look at any list
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'all';
        DeepClonePreview.Response r = preview(q);
        assertSays(r, 'NOT copied, because the plan stops at the most that Salesforce lets one request read:\n- Not looked at: what lies below the record itself');
        assertSays(r, 'Whether records lie there is not known.');
        Assert.areEqual(1, r.recordCount, 'A list that nobody looked at is not in the plan: ' + r.summary);
    }

    @isTest
    static void shouldPointAtTheFirstPath_WhenAListIsAskedForUnderASecondPath() {
        // The parent case hangs under the account and under one of its contacts. It is copied once, through Cases.
        // Its child cases are no default list, so asking for them under the contact only would leave them out.
        update new Case(Id = [SELECT Id FROM Case WHERE Subject = 'Parent case'].Id, ContactId = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id);
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases, Contacts, Contacts.Cases, Contacts.Cases.Cases';
        assertRefused(q, 'are already copied through "Cases"');
    }

    @isTest
    static void shouldCopyALevelLater_WhenItMustPointAtCopiesOfAnother() {
        // A contact role cannot be saved without its contact, so the contacts have to exist first.
        DeepClonePlan.Resolved r = new DeepClonePlan.Resolved();
        List<Schema.SObjectType> types = new List<Schema.SObjectType>{ Account.SObjectType, OpportunityContactRole.SObjectType, Contact.SObjectType };
        List<String> paths = new List<String>{ '', 'Roles', 'Contacts' };
        List<String> parents = new List<String>{ null, 'OpportunityId', 'AccountId' };
        for (Integer i = 0; i < types.size(); i++) {
            DeepClonePlan.Node n = new DeepClonePlan.Node();
            n.objectName = DeepClonePlan.info(types[i]).name;
            n.path = paths[i];
            n.parentField = parents[i];
            n.depth = i == 0 ? 0 : 1;
            n.sourceIds.add(sourceId());
            r.nodes.add(n);
        }
        Test.startTest();
        DeepClonePlan.orderByLinks(r);
        Test.stopTest();
        Assert.areEqual('Contact', r.nodes[1].objectName, 'The level the roles point at goes first.');
        Assert.areEqual('OpportunityContactRole', r.nodes[2].objectName, 'Then the roles.');
    }

    // ---- warnings ---------------------------------------------------------------------------

    @isTest
    static void shouldWarn_WhenWonDealsAreCopied() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Opportunities';
        assertSays(preview(q), 'Opportunities: 1 of them is already won');
    }

    @isTest
    static void shouldNotWarnAboutWonDeals_WhenStageIsReset() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Opportunities';
        q.setFields = 'Opportunity.StageName=' + DeepCloneTestData.OPEN_STAGE;
        assertSilentAbout(preview(q), 'already won');
    }

    @isTest
    static void shouldSayFilesAreShared_WhenFilesAreIncluded() {
        ContentVersion v = new ContentVersion(Title = 'Quote', PathOnClient = 'quote.txt', VersionData = Blob.valueOf('text'));
        insert v;
        insert new ContentDocumentLink(LinkedEntityId = sourceId(), ShareType = 'V',
            ContentDocumentId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :v.Id].ContentDocumentId);
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'ContentDocumentLinks';
        assertSays(preview(q), 'the copies show the SAME files');
    }

    @isTest
    static void shouldWarn_WhenSharingHidesRecords() {
        Id accountId = sourceId();
        insert new Task(WhatId = accountId, Subject = 'Call', Status = [SELECT ApiName FROM TaskStatus WHERE IsClosed = false LIMIT 1].ApiName);
        User u = DeepCloneTestData.standardUser();
        update new Account(Id = accountId, OwnerId = u.Id);
        DeepClonePreview.Response r;
        Boolean hidden;
        System.runAs(u) {
            hidden = [SELECT COUNT() FROM Task WHERE WhatId = :accountId WITH USER_MODE] == 0;
            DeepClonePreview.Request q = plan();
            q.includeChildren = 'Tasks';
            r = preview(q);
        }
        // Whether the task of another user is hidden depends on the activity sharing of the org.
        Assert.areEqual(hidden, r.summary.contains('You do not have access to some records under Tasks'), r.summary);
    }

    @isTest
    static void shouldWarn_WhenEverythingIncludesListsWithoutAccess() {
        User u = DeepCloneTestData.accountOnlyUser();
        update new Account(Id = sourceId(), OwnerId = u.Id);
        DeepClonePreview.Response r;
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'all';
        System.runAs(u) { r = preview(q); }
        assertSays(r, 'You do not have access to some records under');
        Assert.isTrue(r.summary.substringAfter('You do not have access').substringBefore('NOT copied').contains('Contacts'), r.summary);
    }

    @isTest
    static void shouldWarn_WhenOrdersLoseTheirContract() {
        DeepClonePreview.Request q = plan();
        DeepCloneTestData.contractWithOrder(q.sourceRecord);
        q.includeChildren = 'Orders';
        q.excludeChildren = 'Contracts';
        assertSays(preview(q), 'belong to a contract that is not copied');
    }

    @isTest
    static void shouldWarn_WhenAnUnknownListIsLeftOut() {
        DeepClonePreview.Request q = plan();
        q.excludeChildren = 'Spaceships';
        assertSays(preview(q), 'nothing in this plan has that name');
    }

    // ---- admin rules ------------------------------------------------------------------------

    private static Clone_Rule__mdt rule(String objectName, String fieldName) {
        return new Clone_Rule__mdt(Object__c = objectName, Field__c = fieldName);
    }

    @isTest
    static void shouldBlockObjectAndFields_WhenRulesAreActive() {
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ rule('Case', null), rule('Account', 'Phone'), rule(null, 'Email') };
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts, Cases';
        DeepClonePreview.Response r = preview(q);
        assertSays(r, 'Cases (Case): never copied');
        assertSays(r, 'Account: NOT copied, fixed by an admin: Phone');
        assertSays(r, 'Contact: NOT copied, fixed by an admin: Email');
    }

    @isTest
    static void shouldLeaveBlockedObjectOut_WhenEverythingIsAskedFor() {
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ rule('Case', null) };
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'all';
        DeepClonePreview.Response r = preview(q);
        assertSilentAbout(r, '- Cases (Case): 2\n');
        assertSays(r, '- Cases (Case): never copied');
    }

    @isTest
    static void shouldRefuse_WhenTheRecordItselfIsBlocked() {
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ rule('Account', null) };
        assertRefused(plan(), 'records are never copied: an admin rule');
    }

    @isTest
    static void shouldRefuse_WhenABlockedFieldIsRequired() {
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ rule('Opportunity', 'CloseDate') };
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Opportunities';
        assertRefused(q, 'an admin rule never copies its value');
    }

    @isTest
    static void shouldWarn_WhenARuleHasAWrongName() {
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ rule('Nonsense__c', null), rule('Account', 'Nope__c') };
        DeepClonePreview.Response r = preview(plan());
        assertSays(r, 'which does not exist in this org');
        assertSays(r, 'but that field does not exist');
    }
}
