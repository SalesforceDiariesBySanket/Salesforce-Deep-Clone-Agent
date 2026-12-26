/** The template an admin marked as the default for an object: what a clone starts from when it names no template. */
@isTest
private class DeepCloneDefaultTemplateTest {

    private static final String WITH_CONTACTS = '{"includeChildren":"Contacts","setFields":"Name={value} (Copy)"}';
    private static final String WITH_CASES = '{"includeChildren":"Cases"}';

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static DeepClonePreview.Request plan() {
        return DeepCloneTestData.request([SELECT Id FROM Account WHERE Name = 'Clone Source'].Id);
    }

    /** A template for accounts, written directly: only what it holds and whether it is the default matter here. */
    private static void template(String name, String selections, Boolean isDefault) {
        insert new Clone_Template__c(Name = name, Object__c = 'Account', Plan__c = selections, Default__c = isDefault);
    }

    private static DeepClonePreview.Response preview(DeepClonePreview.Request q) {
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        return r;
    }

    // ---- what a preview starts from -----------------------------------------------------------

    @isTest
    static void shouldStartFromTheDefault_WhenTheRequestNamesNoTemplate() {
        template('Standard copy', WITH_CONTACTS, true);
        DeepClonePreview.Response r = preview(plan());
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(3, r.recordCount, 'The account and the two contacts of the template.');
        Assert.isTrue(r.summary.contains('Template: "Standard copy", the default for Account records, set by an admin.'), r.summary);
        Assert.isTrue(r.summary.contains('To clone without this one, ask for no template.'), r.summary);
        Assert.isTrue(r.summary.contains('is set to: {value} (Copy)'), 'Its field change is part of the plan: ' + r.summary);
        Assert.isFalse(r.summary.contains('Saved templates for'), 'A template was used, so none is offered: ' + r.summary);
    }

    @isTest
    static void shouldUseNoTemplate_WhenTheRequestSaysNone() {
        template('Standard copy', WITH_CONTACTS, true);
        DeepClonePreview.Request q = plan();
        q.template = 'None';
        DeepClonePreview.Response r = preview(q);
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(1, r.recordCount, 'Only the account.');
        Assert.isFalse(r.summary.contains('Template: "'), r.summary);
        Assert.isTrue(r.summary.contains('Saved templates for Account: "Standard copy" (the default). None was used.'), r.summary);
    }

    @isTest
    static void shouldLetTheRequestWin_WhenItLeavesOutWhatTheDefaultCopies() {
        template('Standard copy', WITH_CONTACTS, true);
        DeepClonePreview.Request q = plan();
        q.excludeChildren = 'Contacts';
        DeepClonePreview.Response r = preview(q);
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(1, r.recordCount, 'The request leaves the contacts out.');
        Assert.isTrue(r.summary.contains('Template: "Standard copy"'), 'The rest of the template still holds: ' + r.summary);
    }

    @isTest
    static void shouldUseTheNamedTemplate_WhenThereIsAlsoADefault() {
        template('Standard copy', WITH_CONTACTS, true);
        template('Cases only', WITH_CASES, false);
        DeepClonePreview.Request q = plan();
        q.template = 'Cases only';
        DeepClonePreview.Response r = preview(q);
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(3, r.recordCount, 'The account and its two cases, without the contacts of the default.');
        Assert.isTrue(r.summary.contains('Template: "Cases only". Its selections'), r.summary);
        Assert.isFalse(r.summary.contains('the default for'), 'The named template is not the default: ' + r.summary);
    }

    @isTest
    static void shouldUseNone_WhenTwoTemplatesAreTheDefault() {
        template('Standard copy', WITH_CONTACTS, true);
        template('Cases only', WITH_CASES, true);
        DeepClonePreview.Response r = preview(plan());
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(1, r.recordCount, 'Nothing is guessed.');
        Assert.isTrue(r.summary.contains('More than one clone template is marked as the default for Account ("Cases only", "Standard copy"), so none was used.'), r.summary);
    }

    @isTest
    static void shouldGoOnWithoutIt_WhenTheDefaultCannotBeRead() {
        template('Broken', 'not a plan', true);
        DeepClonePreview.Response r = preview(plan());
        Assert.isTrue(r.ok, 'A template nobody asked for does not stop the clone: ' + r.summary);
        Assert.areEqual(1, r.recordCount, 'Only the account.');
        Assert.isTrue(r.summary.contains('The default clone template "Broken" for Account cannot be read, so it was not used.'), r.summary);
    }

    @isTest
    static void shouldNameTheDefault_WhenThePlanItLedToIsRefused() {
        template('Wrong list', '{"includeChildren":"Spaceships"}', true);
        DeepClonePreview.Response r = preview(plan());
        Assert.isFalse(r.ok, r.summary);
        Assert.isTrue(r.summary.contains('includeChildren names "spaceships"'), r.summary);
        Assert.isTrue(r.summary.contains('The default clone template "Wrong list", set by an admin, is part of this request although the request did not name it.'), r.summary);
    }

    @isTest
    static void shouldKeepTheDefaultApart_WhenTheObjectIsAnother() {
        insert new Clone_Template__c(Name = 'For deals', Object__c = 'Opportunity', Plan__c = WITH_CONTACTS, Default__c = true);
        DeepClonePreview.Response r = preview(plan());
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(1, r.recordCount, 'A default for deals says nothing about accounts.');
        Assert.isFalse(r.summary.contains('Template: "'), r.summary);
    }

    // ---- lists ------------------------------------------------------------------------------

    @isTest
    static void shouldMarkTheDefault_WhenTemplatesAreListed() {
        template('Standard copy', WITH_CONTACTS, true);
        template('Cases only', WITH_CASES, false);
        Test.startTest();
        DeepCloneTemplate.Response r = DeepCloneTestData.listTemplates('Account');
        Test.stopTest();
        Assert.isTrue(r.ok, r.message);
        Assert.isTrue(r.message.contains('- "Standard copy" for Account (the default: used when a clone names no template), by '), r.message);
        Assert.isTrue(r.message.contains('- "Cases only" for Account, by '), r.message);
    }

    // ---- who may change a default -------------------------------------------------------------

    /**
     * The user saves a plan as the template "Mine". An admin then makes it the default. The user previews
     * another plan and asks to save it as "Mine" too: agreed is whether they already said yes to replacing it.
     */
    private static DeepCloneTemplate.Response replaceOwnDefault(User u, Boolean agreed) {
        DeepClonePreview.Request q = plan();
        q.setFields = 'Name=Mine';
        update new Account(Id = q.sourceRecord, OwnerId = u.Id);
        System.runAs(u) {
            DeepClonePreview.Response first = DeepCloneTestData.preview(q);
            Assert.isTrue(first.ok, first.summary);
            DeepCloneTemplate.Response made = DeepCloneTestData.saveTemplate(first.jobNumber, 'Mine', false);
            Assert.isTrue(made.ok, made.message);
        }
        Clone_Template__c mine = [SELECT Id FROM Clone_Template__c WHERE Name = 'Mine' WITH SYSTEM_MODE];
        mine.Default__c = true;
        update mine;
        DeepCloneTemplate.Response r;
        q.setFields = 'Name=Changed';
        q.template = 'none';
        System.runAs(u) {
            DeepClonePreview.Response second = DeepCloneTestData.preview(q);
            Assert.isTrue(second.ok, second.summary);
            Test.startTest();
            r = DeepCloneTestData.saveTemplate(second.jobNumber, 'Mine', agreed);
            Test.stopTest();
        }
        return r;
    }

    private static Clone_Template__c mine() {
        return [SELECT Plan__c, Default__c FROM Clone_Template__c WHERE Name = 'Mine' WITH SYSTEM_MODE];
    }

    private static User admin() {
        User u = DeepCloneTestData.standardUser();
        System.runAs(DeepCloneTestData.me()) {
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Deep_Clone_Admin'].Id);
        }
        return u;
    }

    @isTest
    static void shouldRefuseToReplaceADefault_WhenTheUserMayNotSetDefaults() {
        DeepCloneTemplate.Response r = replaceOwnDefault(DeepCloneTestData.standardUser(), true);
        Assert.isFalse(r.ok, r.message);
        Assert.isTrue(r.message.contains('only an admin can change what it holds'), r.message);
        Assert.isTrue(mine().Plan__c.contains('Name=Mine'), 'The default still holds what the admin made the default: ' + mine().Plan__c);
    }

    @isTest
    static void shouldReplaceADefault_WhenTheUserMaySetDefaults() {
        DeepCloneTemplate.Response r = replaceOwnDefault(admin(), true);
        Assert.isTrue(r.ok && r.message.contains('was replaced'), r.message);
        Assert.isTrue(r.message.contains('It is the default for Account records: every clone that names no template now starts from it.'), r.message);
        Assert.isTrue(mine().Plan__c.contains('Name=Changed'), 'It holds the new selections: ' + mine().Plan__c);
        Assert.isTrue(mine().Default__c, 'And it is still the default.');
    }

    @isTest
    static void shouldSayItIsTheDefault_WhenAnAdminIsAskedWhetherToReplaceIt() {
        DeepCloneTemplate.Response r = replaceOwnDefault(admin(), false);
        Assert.isFalse(r.ok, 'Nothing is replaced before the user agrees: ' + r.message);
        Assert.isTrue(r.message.contains('it is the default for Account records: every clone that names no template starts from it'), r.message);
        Assert.isTrue(mine().Plan__c.contains('Name=Mine'), 'It still holds the old selections: ' + mine().Plan__c);
    }
}
