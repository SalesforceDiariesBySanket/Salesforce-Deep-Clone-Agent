// Gives the Deep Clone Settings their first values for the whole org, when there are none yet.
// Run it once after the code is deployed:  sf apex run -o <org alias> -f scripts/default_settings.apex
// It never changes values that exist. Afterwards an admin changes them in Setup, under Custom Settings,
// Deep Clone Settings, Manage.
//
// The objects a clone may start from, and how many levels of related records below the record it may copy.
String allowedObjects = 'Account,Opportunity,Case';
Integer maxLevels = 8;

Deep_Clone_Settings__c s = Deep_Clone_Settings__c.getOrgDefaults();
if (s.Id == null) {
    insert new Deep_Clone_Settings__c(SetupOwnerId = UserInfo.getOrganizationId(), Allowed_Objects__c = allowedObjects, Max_Levels__c = maxLevels);
    System.debug(LoggingLevel.ERROR, '\nDeep Clone Settings created for the whole org: ' + allowedObjects + ', ' + maxLevels + ' levels.');
} else {
    System.debug(LoggingLevel.ERROR, '\nDeep Clone Settings exist already and were not changed: ' + s.Allowed_Objects__c + ', ' + s.Max_Levels__c?.intValue() + ' levels.');
}
