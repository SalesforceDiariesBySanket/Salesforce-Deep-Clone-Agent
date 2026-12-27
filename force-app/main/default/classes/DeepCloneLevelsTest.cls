/** A list that goes on below its own records (sub-cases under cases), the depth limit and the list limit. */
@isTest
private class DeepCloneLevelsTest {

    /** Top > A > B > C, and A2 next to A. */
    @TestSetup
    static void setup() {
        Case top = new Case(Subject = 'Top');
        DeepCloneTestData.save(new List<SObject>{ top });
        Case a = new Case(Subject = 'A', ParentId = top.Id);
        DeepCloneTestData.save(new List<SObject>{ a, new Case(Subject = 'A2', ParentId = top.Id) });
        Case b = new Case(Subject = 'B', ParentId = a.Id);
        DeepCloneTestData.save(new List<SObject>{ b });
        DeepCloneTestData.save(new List<SObject>{ new Case(Subject = 'C', ParentId = b.Id) });
    }

    /** The top case, up to eight levels deep. Every copied case is marked, so that it can be told from its source. */
    private static DeepClonePreview.Request plan() {
        DeepCloneTestData.levels(8);
        DeepClonePreview.Request q = DeepCloneTestData.request([SELECT Id FROM Case WHERE Subject = 'Top'].Id);
        q.setFields = 'Case.SuppliedName=copy';
        return q;
    }

    private static DeepClonePreview.Response preview(DeepClonePreview.Request q) {
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        return r;
    }

    private static void assertSays(DeepClonePreview.Response r, String text) {
        Assert.isTrue(r.ok, r.summary);
        Assert.isTrue(r.summary.contains(text), 'Expected "' + text + '" in: ' + r.summary);
    }

    /** Each copy by its subject, with the subject of the record it hangs under. */
    private static Map<String, String> parentsOfCopies() {
        Map<String, String> out = new Map<String, String>();
        for (Case c : [SELECT Subject, ParentId, Parent.Subject, Parent.SuppliedName FROM Case WHERE SuppliedName = 'copy']) {
            out.put(c.Subject, c.ParentId == null ? null : c.Parent.Subject + (c.Parent.SuppliedName == 'copy' ? '' : ' (the original)'));
        }
        return out;
    }

    // ---- all levels -------------------------------------------------------------------------

    @isTest
    static void shouldCopyEveryLevel_WhenTheListHasAStar() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases*';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        assertSays(p, '- Cases (Case): 4 in 3 levels [requested, all levels]');
        Assert.areEqual(5, p.recordCount, 'The case and its four sub-cases: ' + p.summary);
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Test.stopTest();
        Assert.areEqual('Done', r.status, r.resultMessage);
        Map<String, String> under = parentsOfCopies();
        Assert.areEqual(5, under.size(), 'Five copies.');
        Assert.isNull(under.get('Top'), 'The copy of the top case hangs under nothing.');
        Assert.areEqual('Top', under.get('A'), 'First level.');
        Assert.areEqual('Top', under.get('A2'), 'First level, the second sub-case.');
        Assert.areEqual('A', under.get('B'), 'Second level.');
        Assert.areEqual('B', under.get('C'), 'Third level: every copy hangs under the copy of its parent, not under the original.');
    }

    @isTest
    static void shouldCopyOneLevel_WhenTheListHasNoStar() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases';
        DeepClonePreview.Response r = preview(q);
        assertSays(r, '- Cases (Case): 2 [requested]');
        assertSays(r, 'Cases > Cases (Case): has records');
        Assert.areEqual(3, r.recordCount, 'The case and its two sub-cases.');
    }

    @isTest
    static void shouldKeepTheFilter_WhenTheListGoesOnBelow() {
        DeepClonePreview.Request q = plan();
        q.childFilters = 'Cases*=Subject != \'B\'';
        DeepClonePreview.Response r = preview(q);
        // The line goes on with how many records the condition leaves out. That number is not compared here:
        // it counts the levels that are in the plan, and B lies on a level that is not.
        assertSays(r, '- Cases (Case): 2 [requested, all levels] [filter: Subject != \'B\'');
        Assert.areEqual(3, r.recordCount, 'B does not fit the filter at the second level, and C below it is never reached.');
    }

    @isTest
    static void shouldStopAtALevel_WhenThatLevelIsLeftOut() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases*';
        q.excludeChildren = 'Cases.Cases.Cases';
        DeepClonePreview.Response r = preview(q);
        assertSays(r, '- Cases (Case): 3 in 2 levels [requested, all levels]');
        assertSays(r, 'Cases > Cases > Cases (Case): has records');
        Assert.areEqual(4, r.recordCount, 'Two levels, without C.');
    }

    @isTest
    static void shouldSayTheStarChangesNothing_WhenTheListDoesNotGoOn() {
        Account a = new Account(Name = 'Levels');
        DeepCloneTestData.save(new List<SObject>{ a });
        DeepCloneTestData.save(new List<SObject>{
            new Opportunity(Name = 'Deal', AccountId = a.Id, StageName = DeepCloneTestData.OPEN_STAGE, CloseDate = Date.newInstance(2030, 1, 31)) });
        DeepClonePreview.Request q = DeepCloneTestData.request(a.Id);
        q.includeChildren = 'Opportunities*';
        DeepClonePreview.Response r = preview(q);
        assertSays(r, 'was asked for at all levels, but Opportunity records have no list of that name below them');
        Assert.areEqual(2, r.recordCount, 'The account and its deal.');
    }

    @isTest
    static void shouldRunThePlanItShowed_WhenEverythingAndAStarAreAsked() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'all, Cases*';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        Assert.areEqual(5, p.recordCount, 'Everything, and the sub-cases at all levels: ' + p.summary);
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Test.stopTest();
        Assert.areEqual('Done', r.status, 'The run finds the same records as the preview: ' + r.resultMessage);
        Assert.areEqual(5, parentsOfCopies().size(), 'Five copies.');
    }

    @isTest
    static void shouldKeepTheStar_WhenThePlanIsSavedAsATemplate() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases*';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        DeepCloneTemplate.Response saved = DeepCloneTestData.saveTemplate(p.jobNumber, 'Whole tree', false);
        Assert.isTrue(saved.ok && saved.message.contains('copies also Cases*'), saved.message);
        DeepClonePreview.Request again = DeepCloneTestData.request(q.sourceRecord);
        again.template = 'Whole tree';
        DeepClonePreview.Response r = preview(again);
        assertSays(r, '- Cases (Case): 4 in 3 levels [requested, all levels]');
    }

    // ---- the depth limit --------------------------------------------------------------------

    @isTest
    static void shouldSayWhatLiesBelow_WhenTheDepthLimitEndsAStarredList() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases*';
        DeepCloneTestData.levels(2);
        DeepClonePreview.Response r = preview(q);
        assertSays(r, 'This plan stops 2 levels below the record, the limit for one clone.');
        assertSays(r, 'those are NOT copied: Cases (Case)');
        assertSays(r, 'An admin can raise the limit in Setup, under Custom Settings, Deep Clone Settings.');
        Assert.areEqual(4, r.recordCount, 'Two levels are copied. C lies below them.');
    }

    @isTest
    static void shouldSayWhatLiesBelow_WhenTheDepthLimitEndsBeforeADefaultList() {
        Account a = new Account(Name = 'Levels');
        DeepCloneTestData.save(new List<SObject>{ a });
        Contact buyer = new Contact(LastName = 'Buyer', AccountId = a.Id);
        Opportunity deal = new Opportunity(Name = 'Deal', AccountId = a.Id, StageName = DeepCloneTestData.OPEN_STAGE, CloseDate = Date.newInstance(2030, 1, 31));
        DeepCloneTestData.save(new List<SObject>{ buyer, deal });
        insert new OpportunityContactRole(OpportunityId = deal.Id, ContactId = buyer.Id);
        DeepClonePreview.Request q = DeepCloneTestData.request(a.Id);
        q.includeChildren = 'Opportunities';
        DeepCloneTestData.levels(1);
        DeepClonePreview.Response r = preview(q);
        assertSays(r, 'This plan stops 1 level below the record');
        assertSays(r, 'Opportunities > OpportunityContactRoles (OpportunityContactRole)');
        Assert.areEqual(2, r.recordCount, 'The account and the deal. The contact role of the deal lies below the limit.');
    }

    @isTest
    static void shouldSayNothingAboutTheLimit_WhenNothingLiesBelowIt() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases*';
        DeepCloneTestData.levels(3);
        DeepClonePreview.Response r = preview(q);
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(5, r.recordCount, 'Three levels hold everything.');
        Assert.isFalse(r.summary.contains('This plan stops'), 'The limit is reached, but no record lies below it: ' + r.summary);
    }

    // ---- the list limit ---------------------------------------------------------------------

    @isTest
    static void shouldRefuse_WhenTheLevelsAreMoreListsThanAllowed() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases*';
        DeepCloneTestData.lists(2);
        DeepClonePreview.Response r = preview(q);
        Assert.isFalse(r.ok, 'Three levels are three lists: ' + r.summary);
        Assert.isTrue(r.summary.contains('covers more than 2 related lists'), r.summary);
        Assert.isTrue(r.summary.contains('every level of a list that is copied at all levels counts as one'), r.summary);
        Assert.areEqual(0, [SELECT COUNT() FROM Clone_Job__c WITH SYSTEM_MODE], 'A refused plan saves nothing.');
    }

    @isTest
    static void shouldAccept_WhenThePlanHasAsManyListsAsAllowed() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Cases*';
        DeepCloneTestData.lists(3);
        DeepClonePreview.Response r = preview(q);
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(5, r.recordCount, 'Three levels, three lists.');
    }
}
