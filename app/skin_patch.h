// skin_patch.h - 원본 Access 스킨의 한글 패치.
// 원본 스킨의 글자는 PNG에 그려져 있어서, 사용자의 Access 파일을 바탕으로 라벨 자리를 지우고 한국어를 그린 사본을
// 앱 전용 폴더에 만든다 (~/Library/Application Support/Virus Standalone/Access-ko). 고친 PNG만 새 파일이고
// 나머지는 원본을 가리키는 심볼릭 링크다. 어느 라벨을 어떻게 바꿀지는 앱에 든 표(skin/labels-ko.tsv)에 있다.
// 이 저장소에는 Access 파일이 들어가지 않는다: 표는 좌표와 단어뿐이고 그림은 사용자의 컴퓨터에서 만든다.
#pragma once
#import <Foundation/Foundation.h>

// accessLocation: VSAccessLocation()의 값 (앱 전용 폴더, 또는 @""이면 시스템 위치).
// 한글 사본의 폴더(VTI_ACCESS_DIR로 쓸 경로)를 돌려준다. 이미 같은 표로 만들어 두었으면 다시 만들지 않는다.
// 실패하면 nil과 error.
NSString *VSKoreanAccessDir(NSString *accessLocation, NSString **error);
