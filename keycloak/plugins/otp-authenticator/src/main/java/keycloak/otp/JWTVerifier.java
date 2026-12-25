package keycloak.otp;

import com.nimbusds.jose.crypto.RSASSAVerifier;
import com.nimbusds.jwt.JWTClaimsSet;
import com.nimbusds.jwt.SignedJWT;

import java.security.KeyFactory;
import java.security.interfaces.RSAPublicKey;
import java.security.spec.X509EncodedKeySpec;
import java.util.Base64;
import java.util.Date;

public class JWTVerifier {

    private final RSAPublicKey publicKey;

    public JWTVerifier(String publicKeyPem) throws Exception {
        String cleaned = publicKeyPem
            .replace("-----BEGIN PUBLIC KEY-----", "")
            .replace("-----END PUBLIC KEY-----", "")
            .replaceAll("\\s", "");
        byte[] decoded = Base64.getDecoder().decode(cleaned);
        KeyFactory kf = KeyFactory.getInstance("RSA");
        this.publicKey = (RSAPublicKey) kf.generatePublic(new X509EncodedKeySpec(decoded));
    }

    public JWTClaimsSet verify(String token) throws Exception {
        SignedJWT jwt = SignedJWT.parse(token);

        // 1. Verify signature using backend's public key
        RSASSAVerifier verifier = new RSASSAVerifier(publicKey);
        if (!jwt.verify(verifier)) {
            throw new Exception("Invalid JWT signature");
        }

        JWTClaimsSet claims = jwt.getJWTClaimsSet();

        // 2. Verify expiry
        if (claims.getExpirationTime() == null ||
            claims.getExpirationTime().before(new Date())) {
            throw new Exception("JWT expired");
        }

        // 3. Verify otp_verified = true
        Boolean otpVerified = claims.getBooleanClaim("otp_verified");
        if (otpVerified == null || !otpVerified) {
            throw new Exception("OTP not verified");
        }

        return claims;
    }
}
