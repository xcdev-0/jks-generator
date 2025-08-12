# Kafka용 JKS 자동화 — 두 스크립트 요약

---

## 1) 신뢰 기반 만들기: **truststore & CA 준비 스크립트**

이 스크립트는 실행 시 “truststore를 새로 만들까요?”를 물어봅니다.

- **Yes(y)**: 사설 **CA 개인키/CA 인증서**를 생성하고, CA 인증서를 **truststore(JKS)** 에 `CARoot` 별칭으로 import합니다.
    
- **No(n)**: 이미 가진 **truststore(.jks)** 와 **CA 개인키** 경로를 입력받아 재사용합니다.
    

**산출물**

- `truststore/kafka.truststore.jks` : 클라이언트/서버가 신뢰할 **CA 인증서**를 보관
    
- `truststore/ca-key` : **CA 개인키**(절대 외부 유출 금지)
    

 “이 CA가 서명한 인증서는 신뢰한다”는 기반을 만듭니다.

---

## 2) 서버 인증 완성: **keystore 생성 → CSR 서명 → 최종 keystore**

이 스크립트는 다음을 한 번에 처리합니다.

1. **SAN 파일 작성**  
    내부 FQDN(헤드리스 서비스 와일드카드 포함)과, 외부 접속 시 **공인 IP/DNS** 를 `DNS.n`/`IP.n` 형식으로 모두 기입합니다.
    
2. **keystore 만들기**  
    `keytool -genkey`로 임시 self-signed 인증서를 넣어 둡니다(이건 곧 교체될 임시물).
    
3. **CSR 생성**  
    같은 별칭(스크립트 기준 `localhost`)으로 CSR을 뽑습니다.
    
4. **CA로 서명**  
    truststore에서 **CA 인증서**를 꺼내고, **CA 개인키**로 CSR을 서명합니다.  
    `-extfile openssl-san.cnf -extensions v3_req`로 **SAN이 실제 인증서에 반영**됩니다.
    
5. **체인 정리(import)**  
    keystore에 **CARoot → 서명된 서버 인증서** 순으로 import하여 체인을 완성합니다.
    
6. **중간 파일 정리(선택)**  
    CSR/서명본/시리얼 파일 삭제 여부를 묻고 정리합니다.
    

**산출물**

- `keystore/kafka.keystore.jks` : **서버 개인키 + 서명된 서버 인증서 + (CARoot)**
    

요점: “SAN 반영된 서버 인증서”를 **사설 CA**로 서명해 keystore에 완성합니다.

---

## keystore.sh - 무엇을 바꾸면 되나요? (핵심 체크리스트)

**1) SAN 목록(가장 중요)**

- 내부 통신에 쓰일 모든 이름을 **와일드카드 포함**해 넣으세요
    예: `*.my-kafka-broker-headless.default.svc.cluster.local`
    
- **외부 IP로 접속**하시면 `IP.1 = <공인IP>`를 반드시 추가해주세요
    외부 **DNS 이름**으로 접속하면 `DNS.n = <LB 도메인>`도 포함
    

**2) 별칭과 비밀번호 일관성**

- keystore **별칭(`-alias`)**은 **처음 생성, CSR 생성, 최종 import** 단계에서 **동일**해야 합니다.  
    (예: 스크립트 기본값 `localhost` 유지 또는 통일해서 변경)
    
- `TRUST_STORE_PASS`(truststore), `KEY_STORE_PASS`(keystore), `CA_PASS`(CA 개인키)는 **환경에 맞게 변경**하고 일관되게 사용해주세요
    
- truststore 내 CA 인증서 **별칭**이 `CARoot`가 아니라면, 스크립트의 `-alias CARoot` 부분을 **실제 별칭**으로 바꿔주세요(둘 다 동일하게).
    

**3) 경로/파일명**

- `trust_store_file`, `trust_store_private_key_file` 경로가 **실존**하는지 확인하세요
    
- 만료 기간(`VALIDITY_IN_DAYS`), DN(`-dname`) 등 **조직 표준**에 맞춰 바꿔주세요
    


---

## 빠른 검증

- keystore에 SAN이 들어갔는지 확인:
    
    ```
    keytool -list -v \
      -keystore keystore/kafka.keystore.jks \
      -storepass "<pass>" -alias <별칭>
    ```
    
    `Subject Alternative Name` 항목에서 `DNS.*`, `IP.*`가 보여야 정상입니다.
    

