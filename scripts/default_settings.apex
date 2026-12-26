// Gives the Deep Clone Settings their first values for the whole org, where a value is still empty.
// Run it once after the code is deployed:  sf apex run -o <org alias> -f scripts/default_settings.apex
// It never changes a value that is set. Afterwards an admin changes them in Setup, under Custom Settings,
// Deep Clone Settings, Manage.
//
// How many levels of related records below the record one clone may copy, the most records and related
// lists it may copy, and the number of records above which it runs in the background.
Integer maxLevels = 8;
Integer maxRecords = 5000;
Integer maxLists = 25;
Integer backgroundAbove = 500;

Deep_Clone_Settings__c s = Deep_Clone_Settings__c.getOrgDefaults();
List<String> filled = new List<String>();
if (s.Id == null) { s.SetupOwnerId = UserInfo.getOrganizationId(); }
if (s.Max_Levels__c == null) { s.Max_Levels__c = maxLevels; filled.add('Max Levels'); }
if (s.Max_Records__c == null) { s.Max_Records__c = maxRecords; filled.add('Max Records'); }
if (s.Max_Lists__c == null) { s.Max_Lists__c = maxLists; filled.add('Max Lists'); }
if (s.Background_Above__c == null) { s.Background_Above__c = backgroundAbove; filled.add('Background Above'); }
if (!filled.isEmpty()) { upsert s; }
System.debug(LoggingLevel.ERROR, '\nDeep Clone Settings for the whole org: ' + s.Max_Levels__c.intValue() + ' levels, ' +
    s.Max_Records__c.intValue() + ' records, ' + s.Max_Lists__c.intValue() + ' lists, background above ' + s.Background_Above__c.intValue() + '. ' +
    (filled.isEmpty() ? 'All were set already and nothing was changed.' : 'Filled in now: ' + String.join(filled, ', ') + '.'));
