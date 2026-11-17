@IsTest
private class ReportsUserRedirectControllerTest {

    private class StubTokenProvider implements ReportsUserRedirectController.TokenProvider {
        private final String token;
        private final Boolean shouldThrow;
        StubTokenProvider(String token, Boolean shouldThrow) {
            this.token = token;
            this.shouldThrow = shouldThrow;
        }
        public String getAccessToken(String targetUsername, String consumerKey, String certName, String orgDomainUrl) {
            if (shouldThrow) {
                throw new CalloutException('invalid_grant: user hasn\'t approved this consumer');
            }
            return token;
        }
    }

    private static Reports_User_Redirect_Config__mdt activeConfig() {
        return new Reports_User_Redirect_Config__mdt(
            Is_Active__c = true,
            Target_Username__c = 'reports.user@example.com',
            Consumer_Key__c = 'CONSUMER_KEY',
            Certificate_Name__c = 'TEST_CERT',
            Landing_Path__c = '/lightning/o/Report/home',
            Max_Requests_Per_Minute__c = 5
        );
    }

    /** Creates an active user holding the Reports_User_Redirect custom permission. */
    private static User createUser(Boolean withPermission) {
        String suffix = String.valueOf(Math.abs(Crypto.getRandomLong()));
        User u = new User(
            Alias = 'rru' + suffix.left(4),
            Email = 'rru' + suffix + '@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'RedirectTester',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = UserInfo.getProfileId(),
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = 'rru' + suffix + '@example.com.test'
        );
        insert u;
        if (withPermission) {
            PermissionSet ps = new PermissionSet(Name = 'RRU_Test_' + suffix.left(8), Label = 'RRU Test');
            insert ps;
            CustomPermission cp = [SELECT Id FROM CustomPermission WHERE DeveloperName = :ReportsUserRedirectController.PERMISSION_NAME];
            insert new SetupEntityAccess(ParentId = ps.Id, SetupEntityId = cp.Id);
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
        }
        return u;
    }

    @IsTest
    static void successReturnsFrontdoorUrlAndLogs() {
        User u = createUser(true);
        ReportsUserRedirectController.configOverride = activeConfig();
        ReportsUserRedirectController.tokenProvider = new StubTokenProvider('00Dxx!TOKEN+/=', false);

        ReportsUserRedirectController.RedirectResult res;
        Test.startTest();
        System.runAs(u) {
            res = ReportsUserRedirectController.getRedirectUrl();
        }
        Test.stopTest();

        System.assert(res.success, 'Expected success: ' + res.message);
        System.assert(res.url.contains('/secur/frontdoor.jsp?sid='), 'Expected a frontdoor URL');
        System.assert(res.url.contains(EncodingUtil.urlEncode('00Dxx!TOKEN+/=', 'UTF-8')), 'Token must be URL-encoded');
        System.assert(res.url.endsWith('&retURL=' + EncodingUtil.urlEncode('/lightning/o/Report/home', 'UTF-8')));

        List<Reports_Redirect_Log__c> logs = [
            SELECT Status__c, Initiated_By__c, Target_Username__c, Error_Message__c FROM Reports_Redirect_Log__c];
        System.assertEquals(1, logs.size());
        System.assertEquals('Success', logs[0].Status__c);
        System.assertEquals(u.Id, logs[0].Initiated_By__c);
        System.assertEquals('reports.user@example.com', logs[0].Target_Username__c);
        System.assertEquals(null, logs[0].Error_Message__c);
    }

    @IsTest
    static void userWithoutPermissionIsBlocked() {
        User u = createUser(false);
        ReportsUserRedirectController.configOverride = activeConfig();
        ReportsUserRedirectController.tokenProvider = new StubTokenProvider('SHOULD_NOT_BE_USED', false);

        ReportsUserRedirectController.RedirectResult res;
        System.runAs(u) {
            res = ReportsUserRedirectController.getRedirectUrl();
        }

        System.assert(!res.success);
        System.assertEquals(null, res.url);
        Reports_Redirect_Log__c log = [SELECT Status__c FROM Reports_Redirect_Log__c LIMIT 1];
        System.assertEquals('Blocked', log.Status__c);
    }

    @IsTest
    static void tokenFailureIsReturnedAndLogged() {
        User u = createUser(true);
        ReportsUserRedirectController.configOverride = activeConfig();
        ReportsUserRedirectController.tokenProvider = new StubTokenProvider(null, true);

        ReportsUserRedirectController.RedirectResult res;
        System.runAs(u) {
            res = ReportsUserRedirectController.getRedirectUrl();
        }

        System.assert(!res.success);
        System.assertEquals(null, res.url);
        Reports_Redirect_Log__c log = [SELECT Status__c, Error_Message__c FROM Reports_Redirect_Log__c LIMIT 1];
        System.assertEquals('Failed', log.Status__c, 'Failure row must survive: errors are returned, not thrown');
        System.assert(log.Error_Message__c.contains('invalid_grant'));
    }

    @IsTest
    static void inactiveConfigFailsWithoutCallingTokenProvider() {
        User u = createUser(true);
        Reports_User_Redirect_Config__mdt cfg = activeConfig();
        cfg.Is_Active__c = false;
        ReportsUserRedirectController.configOverride = cfg;
        ReportsUserRedirectController.tokenProvider = new StubTokenProvider('SHOULD_NOT_BE_USED', false);

        ReportsUserRedirectController.RedirectResult res;
        System.runAs(u) {
            res = ReportsUserRedirectController.getRedirectUrl();
        }

        System.assert(!res.success);
        System.assertEquals('Reports access is currently disabled.', res.message);
    }

    @IsTest
    static void rateLimitBlocksAfterMaxAttemptsInOneMinute() {
        User u = createUser(true);
        Reports_User_Redirect_Config__mdt cfg = activeConfig();
        cfg.Max_Requests_Per_Minute__c = 2;
        ReportsUserRedirectController.configOverride = cfg;
        ReportsUserRedirectController.tokenProvider = new StubTokenProvider('TOKEN', false);

        List<ReportsUserRedirectController.RedirectResult> results = new List<ReportsUserRedirectController.RedirectResult>();
        System.runAs(u) {
            for (Integer i = 0; i < 3; i++) {
                results.add(ReportsUserRedirectController.getRedirectUrl());
            }
        }

        System.assert(results[0].success, 'First click allowed');
        System.assert(results[1].success, 'Second click allowed');
        System.assert(!results[2].success, 'Third click within the minute is blocked');
        System.assert(results[2].message.contains('Too many attempts'));

        List<Reports_Redirect_Log__c> blocked = [SELECT Id FROM Reports_Redirect_Log__c WHERE Status__c = 'Blocked'];
        System.assertEquals(1, blocked.size());
    }

    @IsTest
    static void blockedRowsDoNotCountTowardsTheLimit() {
        User u = createUser(true);
        Boolean limited;
        System.runAs(u) {
            insert new List<Reports_Redirect_Log__c>{
                new Reports_Redirect_Log__c(Initiated_By__c = u.Id, Status__c = 'Blocked'),
                new Reports_Redirect_Log__c(Initiated_By__c = u.Id, Status__c = 'Blocked'),
                new Reports_Redirect_Log__c(Initiated_By__c = u.Id, Status__c = 'Success')
            };
            limited = ReportsUserRedirectController.isRateLimited(u.Id, 2);
        }
        System.assert(!limited, 'Only 1 counted attempt, below the limit of 2');
    }

    @IsTest
    static void validateConfigRejectsUnsafeLandingPaths() {
        Reports_User_Redirect_Config__mdt cfg = activeConfig();
        System.assertEquals(null, ReportsUserRedirectController.validateConfig(cfg));

        for (String bad : new List<String>{ 'https://evil.example', '//evil.example', 'lightning/o/Report/home' }) {
            cfg.Landing_Path__c = bad;
            System.assertNotEquals(null, ReportsUserRedirectController.validateConfig(cfg), 'Should reject: ' + bad);
        }

        cfg = activeConfig();
        cfg.Consumer_Key__c = null;
        System.assertNotEquals(null, ReportsUserRedirectController.validateConfig(cfg));
    }
}
