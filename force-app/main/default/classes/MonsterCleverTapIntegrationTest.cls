@IsTest(SeeAllData = true)
public class MonsterCleverTapIntegrationTest {
    
    @IsTest
    static void testInsertAndUpdateFlow() {
        
        Profile p = [
            SELECT Id
            FROM Profile
            WHERE Name = 'Standard User'
            LIMIT 1
        ];
        
        User u1 = new User(
            ProfileId = p.Id,
            LastName = 'User1',
            Email = 'ctu1@test.com',
            Username = 'ctu1' + System.currentTimeMillis() + '@test.com',
            Alias = 'ctu1',
            TimeZoneSidKey = 'Asia/Kolkata',
            LocaleSidKey = 'en_IN',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        
        insert u1;
        
        Lead_Assignment_Members__c lam = new Lead_Assignment_Members__c(
            User__c = u1.Id,
            State_Selection__c = 'Karnataka',
            Years_Of_Experience__c = 5
        );
        
        insert lam;
        
        // Existing Account
        Account existingAcc = new Account(
            Name = 'Existing Lead',
            Email__c = 'existing@test.com',
            RecordTypeId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Person_Account')
            .getRecordTypeId(),
            Last_Activity_Created_Date__c = System.today().addDays(-10)
        );
        
        insert existingAcc;
        
        // New request body
        String jsonBody = JSON.serialize(
            new Map<String, Object>{
                'is_test' => true,
                    'targetId' => 1234,
                    'key_values' => new Map<String, Object>{
                        'key' => 'value'
                            },
                                'profiles' => new List<Object>{
                                    new Map<String, Object>{
                                        'seekerid' => '1',
                                            'fname' => 'New',
                                            'lname' => 'Lead',
                                            'Email' => 'newlead@test.com',
                                            'state' => 'Karnataka',
                                            'utmSource' => 'xyz',
                                            'utmMedium' => 'email',
                                            'utmCampaign' => 'test',
                                            'utmContent' => 'slot',
                                            'utmTerm' => 'callback',
                                            'leadType' => 'SERVICES_SLOT_BOOKING',
                                            'preferredSlot' => new Map<String, Object>{
                                                'type' => 'specific',
                                                'startTime' => '1794025800000',
                                                'endTime' => '1794029400000'
                                            }
                                            },
                                                new Map<String, Object>{
                                                    'seekerid' => '2',
                                                        'fname' => 'Existing',
                                                        'lname' => 'Lead',
                                                        'Email' => 'existing@test.com',
                                                        'state' => 'Delhi',
                                                        'utm_term' => 'legacy-term'
                                                        }
                                }
            }
        );
        
        RestRequest req = new RestRequest();
        req.requestUri = '/services/apexrest/MonsterCleverTapIntegration/';
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(jsonBody);
        
        RestContext.request = req;
        
        Test.startTest();
        String response = MonsterCleverTapIntegration.doPost();
        Test.stopTest();
        
        System.assertEquals('Success', response);
        
        Account inserted = [
            SELECT Id, Email__c, OwnerId, AssignmentReason__c,
                   UTM_Source__c, UTM_Medium__c, UTM_Campaign__c, UTM_Content__c, UTM_Term__c,
                   Lead_Type__c, Preferred_Slot_Type__c, Preferred_Slot_Start__c, Preferred_Slot_End__c,
                   Clevertap_Date__c, Integration_Sources__c, Integration_Tag__c
            FROM Account
            WHERE Email__c = 'newlead@test.com'
            LIMIT 1
        ];
        
        System.assertEquals('newlead@test.com', inserted.Email__c);
        System.assertEquals(u1.Id, inserted.OwnerId);
        System.assertEquals('STATE_USER', inserted.AssignmentReason__c);
        System.assertEquals('xyz', inserted.UTM_Source__c);
        System.assertEquals('email', inserted.UTM_Medium__c);
        System.assertEquals('test', inserted.UTM_Campaign__c);
        System.assertEquals('slot', inserted.UTM_Content__c);
        System.assertEquals('callback', inserted.UTM_Term__c);
        System.assertEquals('SERVICES_SLOT_BOOKING', inserted.Lead_Type__c);
        System.assertEquals('specific', inserted.Preferred_Slot_Type__c);
        System.assertEquals(Datetime.newInstance(1794025800000L), inserted.Preferred_Slot_Start__c);
        System.assertEquals(Datetime.newInstance(1794029400000L), inserted.Preferred_Slot_End__c);
        System.assertEquals(System.today(), inserted.Clevertap_Date__c);
        System.assertEquals('CLEVERTAP', inserted.Integration_Sources__c);
        System.assertEquals('CLEVERTAP_' + Datetime.now().format('yyyy-MM-dd'), inserted.Integration_Tag__c);
        System.assertEquals(1, [SELECT COUNT() FROM UTM_History__c WHERE Account__c = :inserted.Id]);
        
        Account updated = [
            SELECT Id, Email__c, UTM_Term__c
            FROM Account
            WHERE Email__c = 'existing@test.com'
            LIMIT 1
        ];
        
        System.assertEquals(existingAcc.Id, updated.Id);
        System.assertEquals('legacy-term', updated.UTM_Term__c, 'snake_case utm_term should be accepted when utmTerm is absent');
    }
}