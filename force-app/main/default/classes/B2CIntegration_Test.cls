@IsTest
public class B2CIntegration_Test {

    /* ------------------------------
     * 
       Test Data Setup
    ------------------------------ */
    @testSetup
    static void setupData() {

        insert new Trigger__c(
            Name = 'Account',
            Active__c = true
        );

        insert new PA_Owner_Assignment__c(
            Name = 'malek',
            Count__c = 0,
            UserId__c = UserInfo.getUserId(),
            Location__c = 'India'
        );

        insert new PA_Owner_Assignment__c(
            Name = '1',
            Count__c = 0,
            UserId__c = UserInfo.getUserId(),
            Location__c = 'India'
        );

        insert new Account(
            Name = 'Pramodh',
            Email__c = 'test123@gmail.com',
            SalesChannel__c = 'SMB',
            Import_Source__c = 'sssss',
            Lead_Source__c = 'Other',
            APAC_Industry__c = 'Energy',
            No_of_Employees__c = 25,
            Account_Type__c = 'NIT',
            Location__c = 'India',
            Website = 'www.asdfert.com',
            Phone = '+917878787878',
            RegistrationNumber__c = 'asq111111',
            Lead_Account_Status__c = 'Inactive',
            CreditStatus__c = 'OK',
            Integration__c = true,
            Team__c = 'Edtech-Courses'
        );

        insert new Seeker_Skip__c(
            Name = 'test123@gmail.com'
        );
    }

    /* ------------------------------
       Helper: Build JSON Request
    ------------------------------ */
    private static String buildRequestBody(String seekerId, String email, String experience) {
        return JSON.serialize(new Map<String, Object>{
            'seekerid' => seekerId,
            'fname' => 'Pramodh',
            'lname' => 'Prax',
            'Email' => email,
            'alt_email' => 'alt_email@gmail.com',
            'primary_phone' => 'primary_phone',
            'mobile' => 'mobile',
            'currentLocation' => 'India',
            'experience' => experience,
            'categories' => 'Categories',
            'resume' => 'A',
            'industry' => 'Industry',
            'roles' => 'Roles',
            'resId' => 'ResId',
            'salary' => 'Salary',
            'registration' => '2022-05-16T07:37:44z',
            'Updatedate' => '2022-05-16T07:37:44z',
            'nationality' => 'Nationality',
            'address' => 'Address',
            'country' => 'India',
            'source_File' => 'Source_File',
            'attchname' => 'attchname',
            'leadsource' => 'CR',
            'leadscore' => '20',
            'team' => 'Edtech-Courses',
            'highest_education' => '11',
            'passing_year' => '11',
            'company_name' => '11',
            'pageName' => 'career',
            'pageUrl' => 'https://www.foundit.in',
            'programName' => 'PG Certificate',
            'instituteName' => 'Foundit'
        });
    }

    /* ------------------------------
       UTM, lead type, preferred slot and Clevertap retention
    ------------------------------ */
    @IsTest
    static void seekerTest_utmSlotAndRetention() {
        Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(
            buildRequestBody('22222', 'utmslot@gmail.com', '10'));
        // Owner must not resolve to the default 'Cloud' user, otherwise the lead is skipped as Unqualified
        User owner = new User(
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id,
            LastName = 'UtmOwner',
            Email = 'utmowner@test.com',
            Username = 'utmowner' + System.currentTimeMillis() + '@test.com',
            Alias = 'utmown',
            TimeZoneSidKey = 'Asia/Kolkata',
            LocaleSidKey = 'en_IN',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        insert owner;
        List<PA_Owner_Assignment__c> poas = [SELECT Id FROM PA_Owner_Assignment__c];
        for (PA_Owner_Assignment__c poa : poas) poa.UserId__c = owner.Id;
        update poas;
        
        // doPost reads these keys case-sensitively
        payload.put('Country', 'India');
        payload.put('Experience', '10');
        payload.put('utmSource', 'xyz');
        payload.put('utmMedium', 'email');
        payload.put('utmCampaign', 'test');
        payload.put('utmContent', 'slot');
        payload.put('utmTerm', 'callback');
        payload.put('leadType', 'SERVICES_SLOT_BOOKING');
        payload.put('preferredSlot', new Map<String, Object>{
            'type' => 'specific',
            'startTime' => '1794025800000',
            'endTime' => '1794029400000'
        });

        Test.startTest();
        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        RestContext.request.requestBody = Blob.valueOf(JSON.serialize(payload));
        String response = B2CIntegration.doPost();
        Test.stopTest();
        System.assertEquals('Insert Successful', response);

        Account acc = [SELECT Id, UTM_Source__c, UTM_Medium__c, UTM_Campaign__c, UTM_Content__c, UTM_Term__c,
                       Lead_Type__c, Preferred_Slot_Type__c, Preferred_Slot_Start__c, Preferred_Slot_End__c,
                       Integration_Sources__c, Integration_Tag__c
                       FROM Account WHERE Email__c = 'utmslot@gmail.com' LIMIT 1];
        System.assertEquals('xyz', acc.UTM_Source__c);
        System.assertEquals('email', acc.UTM_Medium__c);
        System.assertEquals('test', acc.UTM_Campaign__c);
        System.assertEquals('slot', acc.UTM_Content__c);
        System.assertEquals('callback', acc.UTM_Term__c);
        System.assertEquals('SERVICES_SLOT_BOOKING', acc.Lead_Type__c);
        System.assertEquals('B2C', acc.Integration_Sources__c);
        System.assertEquals('B2C_' + Datetime.now().format('yyyy-MM-dd'), acc.Integration_Tag__c);
        System.assertEquals('specific', acc.Preferred_Slot_Type__c);
        System.assertEquals(Datetime.newInstance(1794025800000L), acc.Preferred_Slot_Start__c);
        System.assertEquals(Datetime.newInstance(1794029400000L), acc.Preferred_Slot_End__c);
        System.assertEquals(1, [SELECT COUNT() FROM UTM_History__c WHERE Account__c = :acc.Id]);
    }

    /* ------------------------------
       Legacy snake_case utm_term is accepted when utmTerm is absent
    ------------------------------ */
    @IsTest
    static void seekerTest_utmTermSnakeCase() {
        Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(
            buildRequestBody('33333', 'utmterm@gmail.com', '10'));
        User owner = new User(
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id,
            LastName = 'UtmTermOwner',
            Email = 'utmtermowner@test.com',
            Username = 'utmtermowner' + System.currentTimeMillis() + '@test.com',
            Alias = 'utmtrm',
            TimeZoneSidKey = 'Asia/Kolkata',
            LocaleSidKey = 'en_IN',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        insert owner;
        List<PA_Owner_Assignment__c> poas = [SELECT Id FROM PA_Owner_Assignment__c];
        for (PA_Owner_Assignment__c poa : poas) poa.UserId__c = owner.Id;
        update poas;

        payload.put('Country', 'India');
        payload.put('Experience', '10');
        payload.put('utm_source', 'legacy-src');
        payload.put('utm_term', 'legacy-term');

        Test.startTest();
        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        RestContext.request.requestBody = Blob.valueOf(JSON.serialize(payload));
        String response = B2CIntegration.doPost();
        Test.stopTest();
        System.assertEquals('Insert Successful', response);

        Account acc = [SELECT Id, UTM_Source__c, UTM_Term__c FROM Account WHERE Email__c = 'utmterm@gmail.com' LIMIT 1];
        System.assertEquals('legacy-src', acc.UTM_Source__c);
        System.assertEquals('legacy-term', acc.UTM_Term__c, 'snake_case utm_term should be accepted when utmTerm is absent');
    }

    /* ------------------------------
       Test 1: Normal Valid Request
    ------------------------------ */
    @IsTest
    static void seekerTest_valid() {

        Test.startTest();

        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        RestContext.request.requestBody =
            Blob.valueOf(buildRequestBody('12345', 'Email@gmail.com', '10'));

        B2CIntegration.doPost();

        Test.stopTest();
    }

    /* ------------------------------
       Test 2: Skip Email Scenario
    ------------------------------ */
    @IsTest
    static void seekerTest_skipEmail() {

        Test.startTest();

        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        RestContext.request.requestBody =
            Blob.valueOf(buildRequestBody('12346', 'test123@gmail.com', '5'));

        B2CIntegration.doPost();

        Test.stopTest();
    }

    /* ------------------------------
       Test 3: Invalid Email Format
    ------------------------------ */
    @IsTest
    static void seekerTest_invalidEmail() {

        Test.startTest();

        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        RestContext.request.requestBody =
            Blob.valueOf(buildRequestBody('12347', 'Emailgmail.com', '8'));

        B2CIntegration.doPost();

        Test.stopTest();
    }

    /* ------------------------------
       Test 4: Duplicate / Repeat Call
    ------------------------------ */
    @IsTest
    static void seekerTest_duplicateRequest() {

        Test.startTest();

        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        RestContext.request.requestBody =
            Blob.valueOf(buildRequestBody('12345', 'Email@gmail.com', '10'));

        B2CIntegration.doPost();
        B2CIntegration.doPost(); // duplicate hit

        Test.stopTest();
    }
}